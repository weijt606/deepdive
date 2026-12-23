import AppKit
import ApplicationServices

enum LogKind {
    case user, info, dim, action, warn, error, success
    /// Progress signals for the status bar; written to the log file but not shown as chat lines.
    case thinking, timing
}

/// Where the agent reports progress and asks the user for decisions.
protocol AgentHost: AnyObject {
    func log(_ kind: LogKind, _ text: String)
    /// The model's reply so far, while it is still arriving; shown in the status bar, never written to the log file.
    func showThought(_ text: String)
    func confirm(_ what: String) async -> Bool
    func ask(_ question: String) async -> String?
}

/// How a run ended.
enum RunOutcome: Equatable {
    case finished, stopped, failed, outOfSteps
}

/// The observe → decide → act loop.
final class Agent {
    let client: LLMClient
    let policy: Policy
    /// Model rounds per task; the benchmark sets its own limit per task.
    var maxSteps = 40
    weak var host: AgentHost?
    /// Per-app consent (see Consent.swift); nil means apps are not asked about (tests, diagnostics).
    var consent: ConsentGate? {
        didSet { reader.consent = consent }
    }

    private let reader: ScreenReader
    private let input = InputController()
    private let settle = UISettle()
    /// Set when an action in the current batch already waited for the screen (opening a page or an app).
    private var settledByAction = false
    private var messages: [JSON] = []
    private var stripReasoning = false
    /// Prompt tokens the conversation may use (`DEEPDIVE_CONTEXT_TOKENS`); see Context.
    let contextBudget: Int
    private var meter = TokenMeter()
    /// Tokens used by the current run, for the log: reported where the API gives usage, estimated otherwise.
    private var runPromptTokens = 0, runCompletionTokens = 0, runRequests = 0, runEstimated = false
    private var lastScreenshot: Screenshot?
    /// The user's own tasks in this conversation, and the sites they approved: opening any other site asks first.
    private var tasksText = ""
    private var approvedHosts: Set<String> = []
    /// Screenshots need both the setting and the Screen Recording permission; without the permission the
    /// screenshot tools are not offered at all, so the model doesn't waste steps on them.
    private var vision: Bool { client.config.vision && CGPreflightScreenCaptureAccess() }

    init(client: LLMClient, policy: Policy, host: AgentHost?) {
        self.client = client
        self.policy = policy
        self.host = host
        contextBudget = Context.budget(from: LLMConfig.normalized(Config.values()))
        reader = ScreenReader(policy: policy)
        reset()
    }

    func reset() {
        messages = [["role": "system", "content": .string(Tools.systemPrompt(vision: vision))]]
        lastScreenshot = nil
        tasksText = ""
        approvedHosts = []
    }

    // MARK: - Loop

    /// The user message that starts a task. An interrupting task tells the model the previous one was cut off.
    static func taskMessage(_ task: String, interrupting: Bool) -> String {
        guard interrupting else { return "Task: \(task)" }
        return "Task: \(task)\n(The user interrupted the previous task with this new instruction. Follow it from the current screen; continue the previous task only if this instruction builds on it.)"
    }

    @discardableResult
    func run(task: String, interrupting: Bool = false) async -> RunOutcome {
        runPromptTokens = 0
        runCompletionTokens = 0
        runRequests = 0
        runEstimated = false
        let outcome = await runSteps(task: task, interrupting: interrupting)
        if runRequests > 0 {
            log(.timing, L("Tokens for this task: \(runEstimated ? "about " : "")\(runPromptTokens) in, \(runCompletionTokens) out, \(runRequests) requests", "本次任务 tokens：\(runEstimated ? "约 " : "")输入 \(runPromptTokens)，输出 \(runCompletionTokens)，共 \(runRequests) 次请求"))
        }
        return outcome
    }

    private func runSteps(task: String, interrupting: Bool) async -> RunOutcome {
        // Compaction keeps the conversation small; this is only a safety net.
        if messages.count > Context.hardMessageCap {
            reset()
            log(.dim, L("(The conversation got too long; earlier context was cleared)", "（对话太长，已清空之前的上下文）"))
        }
        lastScreenshot = nil
        tasksText += "\n" + task.lowercased()
        // The permission may have changed since the last task.
        messages[0] = ["role": "system", "content": .string(Tools.systemPrompt(vision: vision))]
        messages.append(["role": "user", "content": .string(Self.taskMessage(task, interrupting: interrupting))])
        // AXEnhancedUserInterface is switched on only while a task runs (see ScreenReader).
        defer { reader.restoreAccessibilityFlags() }
        await askConsentForFrontmost()
        await attachScreen(image: nil)

        for _ in 1...maxSteps {
            if Task.isCancelled { return stopped() }

            log(.thinking, L("Thinking", "思考中"))
            let started = Date()
            let reply: JSON
            do {
                reply = try await callModel()
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    return stopped()
                }
                log(.error, error.localizedDescription)
                return .failed
            }
            log(.timing, String(format: L("Model took %.1fs", "模型用时 %.1fs"), Date().timeIntervalSince(started)))

            messages.append(cleaned(reply))
            if let text = reply["content"]?.string.map(Self.stripThinking), !text.isEmpty {
                // The live text is throttled, so its end may be missing; it stays up while the step runs.
                host?.showThought(text)
                log(.dim, "💭 " + text)
            }

            let calls = reply["tool_calls"]?.array ?? []
            if calls.isEmpty {
                // Model answered in plain text without a tool call: treat it as the end of the task.
                log(.success, reply["content"]?.string.map(Self.stripThinking) ?? L("Done", "完成"))
                return .finished
            }

            var finished = false
            var halted = false
            var image: String?
            settle.prepare()
            settledByAction = false
            for call in calls {
                let id = call["id"]?.string ?? ""
                let name = call["function"]?["name"]?.string ?? ""
                let rawArgs = call["function"]?["arguments"]?.string ?? "{}"
                var result = "Skipped: an earlier action in this batch changed the screen or failed. Re-plan from the new snapshot."
                if !finished && !halted && !Task.isCancelled {
                    let outcome: Outcome
                    let trimmed = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let args = trimmed.isEmpty ? JSON.object([:]) : JSON.parse(trimmed), args.object != nil {
                        outcome = await execute(name: name, args: args)
                    } else {
                        outcome = Outcome(text: "Error: the arguments were not a valid JSON object.", halt: true)
                    }
                    result = outcome.text
                    finished = outcome.finished
                    halted = outcome.halt
                    if let img = outcome.image { image = img }
                }
                messages.append(["role": "tool", "tool_call_id": .string(id), "content": .string(result)])
            }

            if finished {
                settle.detach()
                return .finished
            }
            if Task.isCancelled {
                settle.detach()
                return stopped()
            }
            // A page or app that was just opened has been waited for already, and nothing ran after it.
            if halted && settledByAction {
                settle.detach()
            } else {
                await waitForUI(.afterActions)
            }
            if Task.isCancelled { return stopped() }
            await askConsentForFrontmost()
            await attachScreen(image: image)
        }
        log(.warn, L("Reached the limit of \(maxSteps) steps, stopping here.", "已达到最多 \(maxSteps) 步，先停在这里。"))
        return .outOfSteps
    }

    /// Waits until the interface stops changing (see UISettle) and logs how long that took.
    private func waitForUI(_ timing: UISettle.Timing) async {
        guard let result = try? await settle.wait(timing) else { return }
        let note = !result.observed ? L("fixed wait", "固定等待") : result.settled ? L("\(result.changes) changes", "\(result.changes) 处变化") : L("still changing at the time limit", "到上限仍在变化")
        log(.timing, String(format: L("UI settled in %.2fs (%@)", "界面稳定 %.2fs（%@）"), result.seconds, note))
    }

    private func log(_ kind: LogKind, _ text: String) {
        host?.log(kind, text)
    }

    private func stopped() -> RunOutcome {
        // How long the stop took, from the hotkey or Stop button to here, where nothing is sent any more.
        // Shown in the window only (.dim lines are not written to the log file).
        if let ms = Stopper.shared.takeStopLatency() { log(.dim, L("(Stopped in \(ms) ms)", "（停止用时 \(ms) ms）")) }
        log(.warn, L("Stopped.", "已停止。"))
        return .stopped
    }

    private func callModel() async throws -> JSON {
        let tools = Tools.definitions(vision: vision)
        let toolTokens = Context.estimateTokens(tools: tools)
        compactIfNeeded(toolTokens: toolTokens)
        let estimate = Context.estimateTokens(messages: messages) + toolTokens
        let reply = try await sendToModel(tools: tools)
        account(reply: reply, estimate: estimate)
        return reply
    }

    /// Shrinks the conversation before a request that would come close to the context budget.
    private func compactIfNeeded(toolTokens: Int) {
        guard let plan = Context.plan(messages, fixedTokens: toolTokens, budget: contextBudget, meter: meter) else { return }
        if let problem = Context.pairingProblem(in: plan.messages) {
            log(.timing, L("Context compaction skipped: \(problem)", "上下文压缩被放弃：\(problem)"))
            return
        }
        let removed = messages.count - plan.messages.count
        messages = plan.messages
        log(.dim, L("(Long context: earlier steps were condensed into a progress summary)", "（上下文较长，已把较早的步骤压缩成进度摘要）"))
        log(.timing, L("Context compacted: about \(plan.before) → \(plan.after) tokens (budget \(contextBudget)), \(removed) messages removed, last \(plan.keptSteps) steps kept", "压缩上下文：约 \(plan.before) → \(plan.after) tokens（预算 \(contextBudget)），去掉 \(removed) 条消息，保留最近 \(plan.keptSteps) 步"))
    }

    /// Logs the request's token use (numbers only) and calibrates the estimate with reported usage.
    private func account(reply: JSON, estimate: Int) {
        runRequests += 1
        if let usage = TokenUsage(reply["usage"]) {
            meter.calibrate(estimated: estimate, actual: usage.prompt)
            runPromptTokens += usage.prompt
            runCompletionTokens += usage.completion
            log(.timing, L("Request tokens: \(usage.prompt) in, \(usage.completion) out (estimated \(estimate), budget \(contextBudget))", "请求 tokens：输入 \(usage.prompt)，输出 \(usage.completion)（估算 \(estimate)，预算 \(contextBudget)）"))
        } else {
            let prompt = meter.calibrated(estimate)
            let completion = Context.estimateTokens(message: cleaned(reply))
            runEstimated = true
            runPromptTokens += prompt
            runCompletionTokens += completion
            log(.timing, L("Request tokens: about \(prompt) in, \(completion) out (estimated, the API reported no usage; budget \(contextBudget))", "请求 tokens：约输入 \(prompt)，输出 \(completion)（估算，接口未返回用量；预算 \(contextBudget)）"))
        }
    }

    private func sendToModel(tools: [JSON]) async throws -> JSON {
        let onRetry: (String, Int, TimeInterval) -> Void = { [weak self] reason, attempt, delay in
            self?.log(.warn, String(format: L("The model service is busy (%@), retrying in %.0f s (%d/%d)", "模型服务繁忙（%@），%.0f 秒后重试（第 %d/%d 次）"), reason, delay, attempt, LLMClient.retryDelays.count))
        }
        // The reply so far, shown in the status bar at most ten times a second.
        let throttle = Throttle(interval: 0.1)
        let onText: (String) -> Void = { [weak self] text in
            let visible = LiveThought.visible(text)
            guard !visible.isEmpty, throttle.ready() else { return }
            self?.host?.showThought(visible)
        }
        do {
            return try await client.chat(messages: messages, tools: tools, onRetry: onRetry, onText: onText)
        } catch let e as APIError where e.status == 400 && e.body.contains("reasoning_content") && !stripReasoning {
            // Some endpoints reject reasoning_content in the input; drop it and retry once.
            stripReasoning = true
            messages = messages.map(cleaned)
            return try await client.chat(messages: messages, tools: tools, onRetry: onRetry, onText: onText)
        }
    }

    /// Lets an update through at most once per `interval`. Used from one task at a time.
    final class Throttle {
        let interval: TimeInterval
        private var last: TimeInterval = -.infinity

        init(interval: TimeInterval) { self.interval = interval }

        func ready(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
            guard now - last >= interval else { return false }
            last = now
            return true
        }
    }

    /// Keeps only the fields the API expects back on an assistant message.
    private func cleaned(_ message: JSON) -> JSON {
        guard var o = message.object, o["role"]?.string == "assistant" else { return message }
        o = o.filter { ["role", "content", "tool_calls", "reasoning_content"].contains($0.key) }
        if stripReasoning { o["reasoning_content"] = nil }
        if o["content"] == nil { o["content"] = .null }
        return .object(o)
    }

    /// Adds the current screen state; older snapshots are replaced by a placeholder to keep the context small.
    /// With vision on, the most recent screenshot stays while click_point can still use it.
    private func attachScreen(image: String?) async {
        var snap = reader.snapshot()
        if snap.retryAfterEnabling, !Task.isCancelled {
            // A Chromium or Electron app builds its accessibility tree only once asked: give it a moment.
            log(.timing, L("Accessibility was just switched on in this web-based app; reading again shortly", "网页类应用刚开启辅助功能，稍等后重新读取"))
            settle.prepare()
            await waitForUI(.afterEnablingAccessibility)
            snap = reader.snapshot()
        }
        if let reason = snap.blockedReason { log(.warn, L("🔒 \(reason). Its content is not sent to the model.", "🔒 \(reason)，内容不会发给模型。")) }
        messages = Context.withNewScreen(messages, snapshot: snap.text, image: image,
                                         keepLastImage: vision && lastScreenshot != nil)
    }

    static func stripThinking(_ text: String) -> String {
        Context.stripThinking(text)
    }

    // MARK: - Actions

    struct Outcome {
        var text: String
        var image: String? = nil
        var finished = false
        /// Stop the rest of the current batch (error or user refusal), so the model re-plans.
        var halt = false
    }

    private func execute(name: String, args: JSON) async -> Outcome {
        let risky = args["risky"]?.bool ?? false
        do {
            if ["click", "type_text", "press_keys", "scroll", "click_point", "screenshot", "focus_window"].contains(name) {
                try guardFrontmost()
            }
            switch name {
            case "click":
                let el = try element(args)
                let double = args["double"]?.bool ?? false
                let what = L("\(double ? "Double-click" : "Click") \(el.display)", "\(double ? "双击" : "点击") \(el.display)")
                // A double-click in Finder opens the file, and a script or app there could run.
                let opensFile = Self.frontmostIsFinder() && (double || Self.isOpenMenuItem(role: el.role, label: el.label))
                // A menu item does what its shortcut does: judge it like that shortcut, and like the submenu it is in.
                let menuRisk = el.role.contains("MenuItem") ? Self.menuItemRisk(el.element) : nil
                var shown = opensFile ? what + L(" (opens a file in Finder)", "（在访达里打开文件）") : what
                if let menuRisk { shown += "（\(menuRisk)）" }
                try await approve(shown, risky: risky || opensFile || menuRisk != nil || Policy.looksRisky(el.label))
                log(.action, what)
                let text = try click(el, double: double)
                // Following a link loads a new page, and opening a menu shows new items: look again first.
                return Outcome(text: text, halt: el.role == "AXLink" || el.role == "AXMenuBarItem")

            case "type_text":
                let text = args["text"]?.string ?? ""
                let el = try args["element_id"].map { _ in try element(args) }
                let submit = args["submit"]?.bool ?? false
                var what = L("Type \"\(LogPrivacy.typed(ScreenReader.truncate(text, 60)))\"", "输入 \"\(LogPrivacy.typed(ScreenReader.truncate(text, 60)))\"")
                if let el { what += L(" into \(el.display)", " 到 \(el.display)") }
                if submit { what += L(" and press Return", " 并回车") }
                let target = el?.element ?? currentPID().flatMap(ScreenReader.focusedElement)
                let submitRisky = submit && !(target.map(Self.isSearchField) ?? false)
                try await approve(what, risky: risky || submitRisky)
                log(.action, what)
                if let el { try await focus(el) }
                if args["replace"]?.bool ?? false {
                    try Task.checkCancellation()
                    try input.press(combo: "cmd+a")
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                let typingPID = currentPID()
                try input.type(text, stillInFront: { [weak self] in typingPID != nil && self?.currentPID() == typingPID })
                if submit {
                    // Stopped after the last character: don't send the message.
                    try Task.checkCancellation()
                    guard typingPID != nil, currentPID() == typingPID else {
                        throw ToolError("Another app came to the front while typing; did not press Return.")
                    }
                    input.press(code: KeyMap.returnKey)
                }
                // Submitting usually changes the page or sends something: look again first.
                return Outcome(text: "Typed \(text.count) characters\(submit ? " and pressed Return" : "").", halt: submit)

            case "press_keys":
                let keys = args["keys"]?.string ?? ""
                let what = L("Press \(keys)", "按键 \(keys)")
                let isEnter = Self.isEnterCombo(keys)
                var keyRisky = Self.isDestructiveCombo(keys) || Self.isLauncherCombo(keys)
                    || (Self.frontmostIsFinder() && Self.isOpenCombo(keys))
                if isEnter {
                    // Cmd/Ctrl+Return is the usual "send" shortcut; plain Return is safe only in a search or address field.
                    let modified = keys.lowercased().contains("cmd") || keys.lowercased().contains("command")
                        || keys.lowercased().contains("ctrl") || keys.lowercased().contains("control")
                    let focused = currentPID().flatMap(ScreenReader.focusedElement)
                    keyRisky = modified || !(focused.map(Self.isSearchField) ?? false)
                }
                try await approve(what, risky: risky || keyRisky)
                log(.action, what)
                try input.press(combo: keys)
                return Outcome(text: "Pressed \(keys).", halt: isEnter)

            case "focus_window":
                let el = try element(args, window: true)
                log(.action, L("Switch to window \(el.display)", "切换到窗口 \(el.display)"))
                guard ScreenReader.raise(window: el.element) else {
                    throw ToolError("Could not bring that window to the front.")
                }
                // Another window is now in front: look at it before doing anything else.
                return Outcome(text: "Brought \(el.display) to the front. Wait for the new screen snapshot before acting.", halt: true)

            case "open_app":
                let app = (args["name"]?.string ?? "").trimmingCharacters(in: .whitespaces)
                guard Policy.isPlainAppName(app) else {
                    throw ToolError("open_app takes an app name such as 'Notes', not a path.")
                }
                guard let appURL = Policy.installedApp(named: app) else {
                    throw ToolError("No app named '\(app)' in /Applications, /System/Applications or ~/Applications. Use the app's English name.")
                }
                let bundleID = Bundle(url: appURL)?.bundleIdentifier
                if let reason = policy.appBlockReason(bundleID: bundleID, name: app) {
                    throw ToolError("Blocked: \(reason). You may not open or operate it.")
                }
                try await requireConsent(appURL: appURL, bundleID: bundleID, name: app)
                log(.action, L("Open app \(app)", "打开应用 \(app)"))
                let text = try await openApp(appURL, name: app)
                return Outcome(text: text + " Wait for the new screen snapshot before acting.", halt: true)

            case "open_url":
                var s = (args["url"]?.string ?? "").trimmingCharacters(in: .whitespaces)
                if !s.contains("://") { s = "https://" + s }
                guard let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      Policy.normalizedHost(url) != nil
                else {
                    throw ToolError("Only http(s) URLs with a host are allowed: \(s)")
                }
                if let reason = policy.urlBlockReason(url) { throw ToolError("Blocked: \(reason).") }
                // Text on a page could ask the model to open a site, its own included, with data in the address.
                // Only sites the user named go ahead; a site approved before goes ahead again only for a
                // plain address without a query or fragment.
                let host = Policy.normalizedHost(url) ?? ""
                let known = Self.isKnownSite(host, tasks: tasksText)
                    || (approvedHosts.contains(host) && url.query == nil && url.fragment == nil)
                let search = Policy.isPlainWebSearch(url)
                try await approve(L("Open URL \(ScreenReader.truncate(s, 200))", "打开网址 \(ScreenReader.truncate(s, 200))"), risky: risky || !(known || search), recheck: false)
                // A search nobody was asked about does not vouch for the search engine's other pages.
                if !search { approvedHosts.insert(host) }
                log(.action, L("Open URL \(s)", "打开网址 \(s)"))
                settle.prepare()
                guard NSWorkspace.shared.open(url) else { throw ToolError("Could not open \(s)") }
                await waitForUI(.afterOpeningURL)
                settledByAction = true
                try Task.checkCancellation()
                return Outcome(text: "Opened \(s). Wait for the new screen snapshot before acting.", halt: true)

            case "scroll":
                let dir = args["direction"]?.string ?? "down"
                let steps = min(max(args["amount"]?.int ?? 5, 1), 30)
                let target = try args["element_id"].map { _ in try element(args) }
                let point = target.map { center($0) } ?? reader.windowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
                guard let point else { throw ToolError("Nothing to scroll") }
                try checkPointBelongsToFrontmost(point)
                let (dx, dy): (Int32, Int32) = switch dir {
                case "up": (0, 3)
                case "left": (3, 0)
                case "right": (-3, 0)
                default: (0, -3)
                }
                log(.action, L("Scroll \(dir) ×\(steps)", "滚动 \(dir) ×\(steps)"))
                try input.scroll(at: point, dx: dx, dy: dy, steps: steps)
                return Outcome(text: "Scrolled \(dir).")

            case "wait":
                let seconds = min(max(args["seconds"]?.double ?? 1, 0), 10)
                log(.action, String(format: L("Wait %.1f s", "等待 %.1f 秒"), seconds))
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                return Outcome(text: "Waited.")

            case "screenshot":
                guard vision else { throw ToolError("Screenshots are not available with this model.") }
                guard let pid = reader.lastPID else { throw ToolError("No app to capture") }
                log(.action, L("Screenshot (current window only)", "截图（只截当前窗口）"))
                let shot = try await Screenshot.captureWindow(pid: pid)
                lastScreenshot = shot
                return Outcome(text: "Screenshot of the frontmost window (\(shot.width)x\(shot.height) px) is attached to the next message. click_point uses this image's pixel coordinates.", image: shot.dataURL)

            case "click_point":
                guard let shot = lastScreenshot else { throw ToolError("Take a screenshot first.") }
                guard shot.pid == currentPID() else {
                    throw ToolError("The screenshot is of a different app. Take a new screenshot first.")
                }
                guard let x = args["x"]?.double, let y = args["y"]?.double,
                      x >= 0, y >= 0, x <= Double(shot.width), y <= Double(shot.height)
                else { throw ToolError("x and y must be inside the screenshot") }
                let p = shot.screenPoint(x: x, y: y)
                let hitLabel = try checkPointBelongsToFrontmost(p)
                let double = args["double"]?.bool ?? false
                var what = L("\(double ? "Double-click" : "Click") at screenshot point (\(Int(x)), \(Int(y)))", "\(double ? "双击" : "点击") 截图坐标 (\(Int(x)), \(Int(y)))")
                if !hitLabel.isEmpty { what += " \"\(ScreenReader.truncate(hitLabel, 40))\"" }
                let opensFile = double && Self.frontmostIsFinder()
                try await approve(opensFile ? what + L(" (opens a file in Finder)", "（在访达里打开文件）") : what, risky: risky || opensFile || Policy.looksRisky(hitLabel))
                log(.action, what)
                input.click(at: p, double: double)
                return Outcome(text: "Clicked at (\(Int(x)), \(Int(y))).")

            case "ask_user":
                let q = args["question"]?.string ?? ""
                log(.info, "❓ " + q)
                guard let answer = await host?.ask(q) else {
                    return Outcome(text: "The user skipped the question.")
                }
                log(.dim, L("(Answered)", "（已回答）"))  // the answer itself is not written to the log
                return Outcome(text: "User answered: \(answer)")

            case "finish":
                log(.success, args["summary"]?.string ?? L("Done", "完成"))
                return Outcome(text: "Done.", finished: true)

            default:
                throw ToolError("Unknown tool \(name)")
            }
        } catch is CancellationError {
            return Outcome(text: "Cancelled by user.", halt: true)
        } catch let declined as Declined {
            log(.warn, L("Step cancelled: \(declined.what)", "已取消这一步：\(declined.what)"))
            return Outcome(text: "The user declined this action. Do not retry it; ask the user what to do instead, or finish.", halt: true)
        } catch {
            log(.error, error.localizedDescription)
            return Outcome(text: "Error: \(error.localizedDescription)", halt: true)
        }
    }

    private struct Declined: Error {
        let what: String
    }

    /// Asks the user to confirm a risky action. Throws if they decline, if the task was stopped while
    /// the dialog was open, or if the screen is no longer the one the action was planned against.
    /// `recheck: false` is for actions that don't send input to the app in front (opening a web address).
    private func approve(_ what: String, risky: Bool, recheck: Bool = true) async throws {
        guard risky else { return }
        guard await host?.confirm(what) ?? false else { throw Declined(what: what) }
        guard recheck else { return }
        // The dialog took focus; wait until the target app is back in front, then check everything again.
        for _ in 0..<20 {
            if let pid = currentPID(), pid == reader.lastPID { break }
            try await Task.sleep(nanoseconds: 75_000_000)
        }
        try Task.checkCancellation()
        try guardFrontmost()
    }

    private func currentPID() -> pid_t? { ScreenReader.frontmostPID() }

    /// Refuses to send input unless the app (and web page) in front is the allowed one the latest
    /// snapshot showed. Fails closed when the frontmost app can't be determined.
    private func guardFrontmost() throws {
        guard let pid = currentPID() else { throw ToolError("Can't tell which app is in front; not acting.") }
        if pid == getpid() {
            throw ToolError("The DeepDive window is in front. Switch to the target app with open_app first.")
        }
        let app = NSRunningApplication(processIdentifier: pid)
        if let reason = policy.appBlockReason(bundleID: app?.bundleIdentifier, name: app?.localizedName) {
            throw ToolError("Blocked: \(reason). You may not operate it.")
        }
        if let reason = consentBlockReason(app) { throw ToolError("Blocked: \(reason). You may not operate it.") }
        if FloatingPanel.hasKeyboardFocus {
            throw ToolError("The DeepDive panel has keyboard focus, so input would go there; not acting. Wait for the new snapshot.")
        }
        guard pid == reader.lastPID else {
            throw ToolError("The app in front changed since the last snapshot. Wait for the new snapshot before acting.")
        }
        if let expected = reader.lastPageKeys {
            let now = ScreenReader.topWebAreaURLs(pid: pid)
            for url in now {
                if let reason = policy.urlBlockReason(url) { throw ToolError("Blocked: \(reason). You may not operate it.") }
            }
            guard !now.isEmpty || expected.isEmpty else {
                throw ToolError("Couldn't confirm which page is open. Wait for the new snapshot before acting.")
            }
            guard Set(now.map(Policy.pageKey)) == expected else {
                throw ToolError("The web page changed since the last snapshot. Wait for the new snapshot before acting.")
            }
        }
    }

    /// Before any coordinate-based input: the point must be on the frontmost (allowed) app's window,
    /// not on DeepDive or a blocked app lying on top. Returns the label of the element there.
    @discardableResult
    private func checkPointBelongsToFrontmost(_ point: CGPoint) throws -> String {
        guard let (hit, owner) = ScreenReader.element(at: point) else {
            throw ToolError("Nothing to act on at that point.")
        }
        guard owner == currentPID(), owner != getpid() else {
            throw ToolError("That point is covered by another app's window; not acting.")
        }
        return ScreenReader.summary(of: hit).text
    }

    /// The element an action targets. Window ids (from the "Other windows" line) are only for focus_window.
    private func element(_ args: JSON, window: Bool = false) throws -> UIElementInfo {
        guard let id = args["element_id"]?.int else { throw ToolError("element_id is required") }
        guard let el = reader.elements[id] else {
            throw ToolError("Element [\(id)] is not in the latest snapshot. Use ids from the most recent screen.")
        }
        guard el.pid == currentPID() else {
            throw ToolError("Element [\(id)] belongs to an app that is no longer in front. Wait for the new snapshot.")
        }
        if window && el.role != "AXWindow" {
            throw ToolError("Element [\(id)] is not a window. focus_window takes an id from the \"Other windows\" line.")
        }
        if !window && el.role == "AXWindow" {
            throw ToolError("Element [\(id)] is another window. Call focus_window with it first, then act in the new snapshot.")
        }
        return el
    }

    /// Search and address fields, where pressing Return only searches or navigates.
    private static func isSearchField(_ el: AXUIElement) -> Bool {
        let info = ScreenReader.summary(of: el)
        if info.subrole == "AXSearchField" { return true }
        guard ["AXTextField", "AXComboBox"].contains(info.role) else { return false }
        let t = info.text.lowercased()
        // Specific phrases only: plain "address" would also match "Email address" fields in forms.
        return ["search", "搜索", "address and search", "address bar", "地址栏", "地址和搜索", "url", "网址", "find", "查找", "location"]
            .contains { t.contains($0) }
    }

    /// Cmd+Delete (move to Trash), Shift+Cmd+Delete (empty Trash) and similar.
    static func isDestructiveCombo(_ keys: String) -> Bool {
        let parts = keys.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init)
        let deleteKey = parts.contains { ["delete", "backspace", "forwarddelete"].contains($0) }
        // Same names `Input.press(combo:)` accepts for Command ("meta", "super") and Option.
        let modified = parts.contains { ["cmd", "command", "⌘", "meta", "super", "alt", "option", "opt", "⌥"].contains($0) }
        return deleteKey && modified
    }

    /// Spotlight and other launchers (Alfred, Raycast) can start any app or script: any modifier plus Space.
    static func isLauncherCombo(_ keys: String) -> Bool {
        let parts = Set(keys.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init))
        let modifiers: Set<String> = ["cmd", "command", "⌘", "meta", "super", "alt", "option", "opt", "⌥", "ctrl", "control", "⌃"]
        return parts.contains("space") && !parts.isDisjoint(with: modifiers)
    }

    /// A menu item that opens the selection, such as Finder's File → Open.
    /// Why clicking this menu item needs confirmation, or nil: its shortcut is one that asks first
    /// (⌘⌫, ⌘O in Finder, launcher keys), or it sits in an "Open With" or "Services" submenu.
    static func menuItemRisk(_ item: AXUIElement) -> String? {
        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var v: AnyObject?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        if let combo = menuShortcut(
            char: attr(item, "AXMenuItemCmdChar") as? String,
            virtualKey: (attr(item, "AXMenuItemCmdVirtualKey") as? NSNumber)?.intValue,
            glyph: (attr(item, "AXMenuItemCmdGlyph") as? NSNumber)?.intValue,
            modifiers: (attr(item, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue)
        {
            if isDestructiveCombo(combo) { return L("same as \(combo)", "相当于 \(combo)") }
            if isLauncherCombo(combo) { return L("same as \(combo)", "相当于 \(combo)") }
            if frontmostIsFinder(), isOpenCombo(combo) { return L("opens a file in Finder", "在访达里打开文件") }
        }
        var titles: [String] = []
        var el: AXUIElement? = item
        for _ in 0..<8 {
            guard let current = el, let parent = attr(current, kAXParentAttribute as String),
                  CFGetTypeID(parent) == AXUIElementGetTypeID()
            else { break }
            let p = parent as! AXUIElement
            if let t = attr(p, kAXTitleAttribute as String) as? String { titles.append(t) }
            el = p
        }
        if let sub = titles.first(where: isRiskySubmenu) { return L("an item in the “\(sub)” menu", "「\(sub)」菜单里的项目") }
        return nil
    }

    /// Submenus whose items open files in other apps or run workflows (Quick Actions).
    static func isRiskySubmenu(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces).lowercased()
        return ["open with", "打开方式", "services", "服务", "quick actions", "快速操作"].contains(t)
    }

    /// Rebuilds a menu item's keyboard shortcut ("cmd+delete") from its accessibility attributes.
    /// Modifiers: bit 0 Shift, bit 1 Option, bit 2 Control, bit 3 set means no Command.
    static func menuShortcut(char: String?, virtualKey: Int?, glyph: Int?, modifiers: Int?) -> String? {
        let key: String
        // Delete, arrows and the like come as control or private-use characters: use the key code for those.
        if let c = char?.trimmingCharacters(in: .whitespaces), c.count == 1,
           let u = c.unicodeScalars.first, u.value >= 0x21, u.value < 0x7F || (u.value >= 0xA0 && !(0xE000...0xF8FF).contains(u.value))
        {
            key = c.lowercased()
        } else if let k = virtualKey, let named = [51: "delete", 117: "forwarddelete", 49: "space", 125: "down", 36: "return"][k] {
            key = named
        } else if let g = glyph, let named = [23: "delete", 10: "forwarddelete", 9: "space", 106: "down", 11: "return"][g] {
            key = named
        } else {
            return nil
        }
        let m = modifiers ?? 0
        var parts: [String] = []
        if m & 8 == 0 { parts.append("cmd") }
        if m & 4 != 0 { parts.append("ctrl") }
        if m & 2 != 0 { parts.append("alt") }
        if m & 1 != 0 { parts.append("shift") }
        return (parts + [key]).joined(separator: "+")
    }

    static func isOpenMenuItem(role: String, label: String) -> Bool {
        let l = label.lowercased()
        return role.contains("MenuItem") && (l.contains("open") || l.contains("打开"))
    }

    /// Shortcuts that open the selected file in Finder.
    static func isOpenCombo(_ keys: String) -> Bool {
        let parts = Set(keys.lowercased().replacingOccurrences(of: " ", with: "").split(separator: "+").map(String.init))
        let cmd = !parts.isDisjoint(with: ["cmd", "command", "⌘", "meta", "super"])
        return cmd && !parts.isDisjoint(with: ["o", "down", "downarrow", "arrowdown"])
    }

    static func frontmostIsFinder() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    /// Whether the user named this site in a task.
    static func isKnownSite(_ host: String, tasks: String) -> Bool {
        guard !host.isEmpty else { return false }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // The whole domain name, not part of a longer one ("github.com" does not vouch for "hub.com").
        let pattern = "(?<![a-z0-9.-])" + NSRegularExpression.escapedPattern(for: bare) + "(?![a-z0-9-]|\\.[a-z0-9])"
        return tasks.range(of: pattern, options: .regularExpression) != nil
    }

    static func isEnterCombo(_ keys: String) -> Bool {
        let last = keys.lowercased().split(separator: "+").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return last == "return" || last == "enter"
    }

    private func center(_ el: UIElementInfo) -> CGPoint {
        let f = ScreenReader.currentFrame(of: el.element) ?? el.frame
        return CGPoint(x: f.midX, y: f.midY)
    }

    private func click(_ el: UIElementInfo, double: Bool) throws -> String {
        if el.role == "AXMenuBarItem", !double {
            // The app may answer only after its menu closes, so the press can time out although the menu
            // opened; a mouse click on top of that would close it again. Check whether it is open instead.
            AXUIElementSetMessagingTimeout(el.element, 0.5)
            let result = AXUIElementPerformAction(el.element, kAXPressAction as CFString)
            if result == .success || ScreenReader.copyBool(el.element, kAXSelectedAttribute) == true {
                return "Opened menu \(el.display)."
            }
        }
        let noPress: Set<String> = ["AXStaticText", "AXImage", "AXHeading", "AXTextField", "AXTextArea"]
        if !double, !noPress.contains(el.role) {
            var names: CFArray?
            if AXUIElementCopyActionNames(el.element, &names) == .success,
               let actions = names as? [String], actions.contains(kAXPressAction),
               AXUIElementPerformAction(el.element, kAXPressAction as CFString) == .success
            {
                return "Pressed \(el.display)."
            }
        }
        let p = center(el)
        try checkPointBelongsToFrontmost(p)
        input.click(at: p, double: double)
        return "Clicked \(el.display)."
    }

    private func focus(_ el: UIElementInfo) async throws {
        let result = AXUIElementSetAttributeValue(el.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        if result != .success {
            let p = center(el)
            try checkPointBelongsToFrontmost(p)
            input.click(at: p)
        }
        try await Task.sleep(nanoseconds: 150_000_000)
    }

    private func openApp(_ appURL: URL, name: String) async throws -> String {
        let before = currentPID()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = [appURL.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        // `open` usually returns at once; wait for it without blocking, and give up if the task is stopped.
        let exited = LockedFlag()
        p.terminationHandler = { _ in exited.set() }
        try p.run()
        while !exited.isSet {
            if Task.isCancelled {
                p.terminate()
                throw CancellationError()
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw ToolError("Could not open app '\(name)'. \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        // Wait until the app is in front.
        for _ in 0..<30 {
            try Task.checkCancellation()
            if let pid = currentPID(), pid != before { break }
            if let front = NSWorkspace.shared.frontmostApplication?.localizedName,
               front.localizedCaseInsensitiveContains(name) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        await waitForUI(.afterOpeningApp)
        settledByAction = true
        try Task.checkCancellation()
        // Check what actually came to the front, in case the name resolved to something unexpected.
        if let pid = currentPID(), let app = NSRunningApplication(processIdentifier: pid),
           let reason = policy.appBlockReason(bundleID: app.bundleIdentifier, name: app.localizedName)
        {
            throw ToolError("Blocked: \(reason). You may not operate it.")
        }
        return "Opened \(name)."
    }
}

/// A flag that one thread sets and another reads.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
