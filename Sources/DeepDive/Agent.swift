import CoreGraphics
import Foundation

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
        didSet { backend.consent = consent }
    }

    /// The desktop being operated (see DesktopBackend).
    let backend: DesktopBackend
    /// Set when an action in the current batch already waited for the screen (opening a page or an app).
    var settledByAction = false
    var messages: [JSON] = []
    private var stripReasoning = false
    /// Prompt tokens the conversation may use (`DEEPDIVE_CONTEXT_TOKENS`); see Context.
    let contextBudget: Int
    private var meter = TokenMeter()
    /// Tokens used by the current run, for the log: reported where the API gives usage, estimated otherwise.
    private var runPromptTokens = 0, runCompletionTokens = 0, runRequests = 0, runEstimated = false
    private var lastScreenshot: Screenshot?
    /// The steps of the current or last task that worked, for "Save as Skill" (see Skill.swift). In memory only.
    private(set) var recording: SkillDraft?
    /// Whether the action being carried out needed the user's confirmation.
    private var askedToConfirm = false
    /// Steps of the current or last skill that ran without the model (see SkillReplay.swift).
    var replayedSteps = 0
    /// The user's own tasks in this conversation, and the sites they approved: opening any other site asks first.
    var tasksText = ""
    private var approvedHosts: Set<String> = []
    /// Screenshots need both the setting and the Screen Recording permission; without the permission the
    /// screenshot tools are not offered at all, so the model doesn't waste steps on them.
    private var vision: Bool { client.config.vision && backend.canCaptureScreen }

    init(client: LLMClient, policy: Policy, host: AgentHost?, backend: DesktopBackend? = nil) {
        self.client = client
        self.policy = policy
        self.host = host
        contextBudget = Context.budget(from: LLMConfig.normalized(Config.values()))
        self.backend = backend ?? MacBackend(policy: policy)
        reset()
    }

    func reset() {
        messages = [["role": "system", "content": .string(Tools.systemPrompt(vision: vision))]]
        lastScreenshot = nil
        tasksText = ""
        approvedHosts = []
        recording = nil
    }

    // MARK: - Loop

    /// The user message that starts a task. An interrupting task tells the model the previous one was cut off.
    static func taskMessage(_ task: String, interrupting: Bool) -> String {
        guard interrupting else { return "Task: \(task)" }
        return "Task: \(task)\n(The user interrupted the previous task with this new instruction. Follow it from the current screen; continue the previous task only if this instruction builds on it.)"
    }

    @discardableResult
    func run(task: String, interrupting: Bool = false) async -> RunOutcome {
        replayedSteps = 0
        return await metered { await self.runSteps(task: task, interrupting: interrupting) }
    }

    /// Runs a task and logs the tokens it used.
    func metered(_ body: () async -> RunOutcome) async -> RunOutcome {
        runPromptTokens = 0
        runCompletionTokens = 0
        runRequests = 0
        runEstimated = false
        let outcome = await body()
        if runRequests > 0 {
            log(.timing, L("Tokens for this task: \(runEstimated ? "about " : "")\(runPromptTokens) in, \(runCompletionTokens) out, \(runRequests) requests", "本次任务 tokens：\(runEstimated ? "约 " : "")输入 \(runPromptTokens)，输出 \(runCompletionTokens)，共 \(runRequests) 次请求"))
        }
        return outcome
    }

    /// `skillValues` is set when the model takes over from a skill: what the user typed for that run.
    func runSteps(task: String, interrupting: Bool, skillValues: [String: String]? = nil) async -> RunOutcome {
        // Compaction keeps the conversation small; this is only a safety net.
        if messages.count > Context.hardMessageCap {
            reset()
            log(.dim, L("(The conversation got too long; earlier context was cleared)", "（对话太长，已清空之前的上下文）"))
        }
        lastScreenshot = nil
        // An interrupting instruction is only the end of a longer task, so it is no recipe by itself.
        recording = interrupting || skillValues != nil ? nil : SkillDraft(task: task)
        // A skill's own text is not something the user just asked for, so it does not vouch for sites.
        if skillValues == nil { tasksText += "\n" + task.lowercased() }
        // The permission may have changed since the last task.
        messages[0] = ["role": "system", "content": .string(Tools.systemPrompt(vision: vision))]
        messages.append(["role": "user", "content": .string(Self.taskMessage(task, interrupting: interrupting))])
        // AXEnhancedUserInterface is switched on only while a task runs (see ScreenReader).
        defer { backend.taskEnded() }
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
            backend.prepareToSettle()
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
                        let steps = recording == nil ? [] : skillSteps(name: name, args: args)
                        askedToConfirm = false
                        outcome = await execute(name: name, args: args)
                        for var step in steps where !outcome.failed {
                            if step.step.action != .model { step.step.confirm = askedToConfirm }
                            recording?.add(step.step, typed: step.typed)
                        }
                    } else {
                        outcome = Outcome(text: "Error: the arguments were not a valid JSON object.", halt: true, failed: true)
                    }
                    result = outcome.text
                    finished = outcome.finished
                    halted = outcome.halt
                    if let img = outcome.image { image = img }
                }
                messages.append(["role": "tool", "tool_call_id": .string(id), "content": .string(result)])
            }

            if finished {
                backend.stopWatching()
                return .finished
            }
            if Task.isCancelled {
                backend.stopWatching()
                return stopped()
            }
            // A page or app that was just opened has been waited for already, and nothing ran after it.
            if halted && settledByAction {
                backend.stopWatching()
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
    func waitForUI(_ timing: UISettle.Timing) async {
        guard let result = try? await backend.waitUntilSettled(timing) else { return }
        let note = !result.observed ? L("fixed wait", "固定等待") : result.settled ? L("\(result.changes) changes", "\(result.changes) 处变化") : L("still changing at the time limit", "到上限仍在变化")
        log(.timing, String(format: L("UI settled in %.2fs (%@)", "界面稳定 %.2fs（%@）"), result.seconds, note))
    }

    func log(_ kind: LogKind, _ text: String) {
        host?.log(kind, text)
    }

    func stopped() -> RunOutcome {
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
        let snap = await readScreen()
        messages = Context.withNewScreen(messages, snapshot: snap.text, image: image,
                                         keepLastImage: vision && lastScreenshot != nil)
    }

    func readScreen() async -> ScreenSnapshot {
        var snap = backend.snapshot()
        if snap.retryAfterEnabling, !Task.isCancelled {
            // A Chromium or Electron app builds its accessibility tree only once asked: give it a moment.
            log(.timing, L("Accessibility was just switched on in this web-based app; reading again shortly", "网页类应用刚开启辅助功能，稍等后重新读取"))
            backend.prepareToSettle()
            await waitForUI(.afterEnablingAccessibility)
            snap = backend.snapshot()
        }
        if let reason = snap.blockedReason { log(.warn, L("🔒 \(reason). Its content is not sent to the model.", "🔒 \(reason)，内容不会发给模型。")) }
        return snap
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
        /// The action did not happen, or not completely.
        var failed = false
        /// The user said no.
        var declined = false
    }

    func execute(name: String, args: JSON) async -> Outcome {
        let risky = args["risky"]?.bool ?? false
        do {
            if ["click", "type_text", "press_keys", "scroll", "click_point", "screenshot", "focus_window", "fill_form", "drag", "draw"].contains(name) {
                try guardFrontmost()
            }
            switch name {
            case "click":
                let el = try element(args)
                let double = args["double"]?.bool ?? false
                let what = L("\(double ? "Double-click" : "Click") \(shown(el))", "\(double ? "双击" : "点击") \(shown(el))")
                // A double-click in Finder opens the file, and a script or app there could run.
                let opensFile = frontmostIsFinder() && (double || Self.isOpenMenuItem(role: el.role, label: el.label))
                // A menu item does what its shortcut does: judge it like that shortcut, and like the submenu it is in.
                let menuRisk = el.role.contains("MenuItem") ? menuItemRisk(el.element) : nil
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
                if let el { what += L(" into \(shown(el))", " 到 \(shown(el))") }
                if submit { what += L(" and press Return", " 并回车") }
                let target = el.map { backend.summary(of: $0.element) } ?? currentPID().flatMap(backend.focusedElement)
                let submitRisky = submit && !(target.map(Self.isSearchField) ?? false)
                try await approve(what, risky: risky || submitRisky)
                log(.action, what)
                if let el { try await focus(el) }
                if args["replace"]?.bool ?? false {
                    try Task.checkCancellation()
                    try backend.press(combo: "cmd+a")
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                let typingPID = currentPID()
                try backend.type(text, stillInFront: { [weak self] in typingPID != nil && self?.currentPID() == typingPID })
                if submit {
                    // Stopped after the last character: don't send the message.
                    try Task.checkCancellation()
                    guard typingPID != nil, currentPID() == typingPID else {
                        throw ToolError("Another app came to the front while typing; did not press Return.")
                    }
                    backend.pressReturn()
                }
                // Submitting usually changes the page or sends something: look again first.
                return Outcome(text: "Typed \(text.count) characters\(submit ? " and pressed Return" : "").", halt: submit)

            case "press_keys":
                let keys = args["keys"]?.string ?? ""
                let what = L("Press \(keys)", "按键 \(keys)")
                let isEnter = Self.isEnterCombo(keys)
                var keyRisky = Self.isDestructiveCombo(keys) || Self.isLauncherCombo(keys)
                    || (frontmostIsFinder() && Self.isOpenCombo(keys))
                if isEnter {
                    // Cmd/Ctrl+Return is the usual "send" shortcut; plain Return is safe only in a search or address field.
                    let modified = keys.lowercased().contains("cmd") || keys.lowercased().contains("command")
                        || keys.lowercased().contains("ctrl") || keys.lowercased().contains("control")
                    let focused = currentPID().flatMap(backend.focusedElement)
                    keyRisky = modified || !(focused.map(Self.isSearchField) ?? false)
                }
                try await approve(what, risky: risky || keyRisky)
                log(.action, what)
                try backend.press(combo: keys)
                return Outcome(text: "Pressed \(keys).", halt: isEnter)

            case "focus_window":
                let el = try element(args, window: true)
                log(.action, L("Switch to window \(el.display)", "切换到窗口 \(el.display)"))
                guard backend.raise(window: el.element) else {
                    throw ToolError("Could not bring that window to the front.")
                }
                // Another window is now in front: look at it before doing anything else.
                return Outcome(text: "Brought \(el.display) to the front. Wait for the new screen snapshot before acting.", halt: true)

            case "open_app":
                let app = (args["name"]?.string ?? "").trimmingCharacters(in: .whitespaces)
                guard Policy.isPlainAppName(app) else {
                    throw ToolError("open_app takes an app name such as 'Notes', not a path.")
                }
                guard let (appURL, bundleID) = backend.installedApp(named: app) else {
                    throw ToolError("No app named '\(app)' in /Applications, /System/Applications or ~/Applications. Use the app's English name.")
                }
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
                backend.prepareToSettle()
                guard backend.open(url) else { throw ToolError("Could not open \(s)") }
                await waitForUI(.afterOpeningURL)
                settledByAction = true
                try Task.checkCancellation()
                return Outcome(text: "Opened \(s). Wait for the new screen snapshot before acting.", halt: true)

            case "scroll":
                let dir = args["direction"]?.string ?? "down"
                let steps = min(max(args["amount"]?.int ?? 5, 1), 30)
                let target = try args["element_id"].map { _ in try element(args) }
                let point = target.map { center($0) } ?? backend.windowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
                guard let point else { throw ToolError("Nothing to scroll") }
                try checkPointBelongsToFrontmost(point)
                let (dx, dy): (Int32, Int32) = switch dir {
                case "up": (0, 3)
                case "left": (3, 0)
                case "right": (-3, 0)
                default: (0, -3)
                }
                log(.action, L("Scroll \(dir) ×\(steps)", "滚动 \(dir) ×\(steps)"))
                try backend.scroll(at: point, dx: dx, dy: dy, steps: steps)
                return Outcome(text: "Scrolled \(dir).")

            case "wait":
                let seconds = min(max(args["seconds"]?.double ?? 1, 0), 10)
                log(.action, String(format: L("Wait %.1f s", "等待 %.1f 秒"), seconds))
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                return Outcome(text: "Waited.")

            case "screenshot":
                guard vision else { throw ToolError("Screenshots are not available with this model.") }
                guard let pid = backend.lastPID else { throw ToolError("No app to capture") }
                log(.action, L("Screenshot (current window only)", "截图（只截当前窗口）"))
                let shot = try await backend.captureWindow(pid: pid)
                lastScreenshot = shot
                return Outcome(text: "Screenshot of the frontmost window (\(shot.width)x\(shot.height) px) is attached to the next message. click_point and draw use this image's pixel coordinates.", image: shot.dataURL)

            case "click_point":
                let shot = try usableScreenshot()
                guard let x = args["x"]?.double, let y = args["y"]?.double, let p = shot.pointInside(x: x, y: y)
                else { throw ToolError("x and y must be inside the screenshot") }
                let hitLabel = try checkPointBelongsToFrontmost(p)
                let double = args["double"]?.bool ?? false
                var what = L("\(double ? "Double-click" : "Click") at screenshot point (\(Int(x)), \(Int(y)))", "\(double ? "双击" : "点击") 截图坐标 (\(Int(x)), \(Int(y)))")
                if !hitLabel.isEmpty { what += " \"\(ScreenReader.truncate(hitLabel, 40))\"" }
                let opensFile = double && frontmostIsFinder()
                try await approve(opensFile ? what + L(" (opens a file in Finder)", "（在访达里打开文件）") : what, risky: risky || opensFile || Policy.looksRisky(hitLabel))
                log(.action, what)
                backend.click(at: p, double: double)
                return Outcome(text: "Clicked at (\(Int(x)), \(Int(y))).")

            case "fill_form":
                return try await fillForm(args, risky: risky)

            case "drag":
                return try await drag(args, risky: risky)

            case "draw":
                return try await draw(args, risky: risky)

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
            return Outcome(text: "Cancelled by user.", halt: true, failed: true)
        } catch let declined as Declined {
            log(.warn, L("Step cancelled: \(declined.what)", "已取消这一步：\(declined.what)"))
            return Outcome(text: "The user declined this action. Do not retry it; ask the user what to do instead, or finish.", halt: true, failed: true, declined: true)
        } catch {
            log(.error, error.localizedDescription)
            return Outcome(text: "Error: \(error.localizedDescription)", halt: true, failed: true)
        }
    }

    // MARK: - Forms, dragging and drawing

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

    private func fillForm(_ args: JSON, risky: Bool) async throws -> Outcome {
        let list = args["fields"]?.array ?? []
        guard (1...Tools.maxFormFields).contains(list.count) else {
            throw ToolError("fields must hold 1 to \(Tools.maxFormFields) entries")
        }
        // Check the whole form before typing anything.
        let fields = try list.map { item -> (el: UIElementInfo, text: String) in
            let el = try element(item)
            guard let text = item["text"]?.string else { throw ToolError("Field [\(el.id)] has no text") }
            guard Self.textRoles.contains(el.role) else {
                throw ToolError("Element [\(el.id)] is not a text field. Use click for it.")
            }
            guard backend.summary(of: el.element).subrole != SkillRecorder.passwordField else {
                throw ToolError("Element [\(el.id)] is a password field. Ask the user to fill it in.")
            }
            // A line break in a one-line field would submit the form.
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
            return (el, lines.joined(separator: el.role == "AXTextArea" ? "\n" : " "))
        }
        guard Set(fields.map(\.el.id)).count == fields.count else { throw ToolError("A field is listed twice") }

        let texts = fields.map { "\(shown($0.el)): \"\(LogPrivacy.typed(ScreenReader.truncate($0.text, 60)))\"" }
        let what = L("Fill \(fields.count) fields: ", "填写 \(fields.count) 栏：") + texts.joined(separator: L("; ", "；"))
        try await approve(what, risky: risky)
        log(.action, what)

        for (i, field) in fields.enumerated() {
            do {
                try Task.checkCancellation()
                // Filling a field can change the page.
                if i > 0 { try await guardStillFrontmost() }
                try await focusExactly(field.el)
                // The field can keep the focus of its app while another app is already in front.
                try await guardStillFrontmost()
                let pid = backend.lastPID
                try backend.press(combo: "cmd+a")
                try await Task.sleep(nanoseconds: 30_000_000)
                guard currentPID() == pid else { throw ToolError("Another app came to the front; stopped.") }
                if field.text.isEmpty { try backend.press(combo: "delete") }
                try backend.type(field.text, stillInFront: { [weak self] in pid != nil && self?.currentPID() == pid })
            } catch let error as ToolError {
                throw ToolError("\(error.message) (\(i) of \(fields.count) fields were filled before that.)")
            }
        }

        // Some pages reformat or reject what was typed, sometimes only once the next field is used.
        try await Task.sleep(nanoseconds: 100_000_000)
        try await guardStillFrontmost()
        var problems: [String] = []
        for field in fields {
            guard let shown = backend.value(of: field.el.element) else {
                problems.append("[\(field.el.id)] can't be read back")
                continue
            }
            if Self.sameText(shown, field.text) { continue }
            problems.append("[\(field.el.id)] now shows \"\(ScreenReader.truncate(Policy.redact(ScreenReader.clean(shown)), 80))\"")
        }
        if problems.isEmpty { return Outcome(text: "Filled \(fields.count) fields; all show the text given. Nothing was submitted.") }
        log(.warn, L("\(problems.count) of \(fields.count) fields could not be confirmed", "\(fields.count) 栏里有 \(problems.count) 栏没能确认"))
        return Outcome(text: "Typed into \(fields.count) fields, but check these: \(problems.joined(separator: "; ")). Nothing was submitted.", halt: true)
    }

    /// Focuses a field and makes sure that it, and nothing else, has the focus: what comes next replaces its text.
    private func focusExactly(_ el: UIElementInfo) async throws {
        func focused() async throws -> Bool {
            for _ in 0..<8 {
                if backend.isFocused(el.element, pid: el.pid) { return true }
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            return false
        }
        if backend.focus(el.element), try await focused() { return }
        guard let frame = backend.frame(of: el.element) else { throw ToolError("Field [\(el.id)] is no longer on the screen.") }
        let p = CGPoint(x: frame.midX, y: frame.midY)
        try checkPointBelongsToFrontmost(p)
        // A suggestion list or dialog may cover the field by now.
        guard let hit = backend.element(at: p)?.summary, Self.textRoles.contains(hit.role) else {
            throw ToolError("Field [\(el.id)] is covered by something else.")
        }
        backend.click(at: p, double: false)
        guard try await focused() else { throw ToolError("Could not put the cursor into field [\(el.id)]; nothing was typed there.") }
    }

    /// Compares texts without regard to line breaks and repeated spaces.
    static func sameText(_ a: String, _ b: String) -> Bool {
        func words(_ s: String) -> [Substring] { s.split(whereSeparator: \.isWhitespace) }
        return words(a) == words(b)
    }

    private func drag(_ args: JSON, risky: Bool) async throws -> Outcome {
        let from = try element(args)
        let target = try args["to_element_id"].map { try element(["element_id": $0]) }
        let fraction = args["to_fraction"]?.double
        guard (target == nil) != (fraction == nil) else { throw ToolError("Give either to_element_id or to_fraction") }
        if let fraction {
            guard from.role == "AXSlider" else { throw ToolError("to_fraction works only for sliders") }
            guard (0...1).contains(fraction) else { throw ToolError("to_fraction must be between 0 and 1") }
            // Some web pages describe only the knob, so the length of the track is unknown.
            let f = backend.frame(of: from.element) ?? from.frame
            guard max(f.width, f.height) >= 3 * min(f.width, f.height) else {
                throw ToolError("Only the knob of this slider can be seen. Click it and use the arrow keys, home or end.")
            }
        }
        // Pressing and releasing on a menu item chooses it, which click checks more closely.
        guard target?.id != from.id, ![from, target].contains(where: { $0?.role.contains("Menu") == true }) else {
            throw ToolError("drag needs two different elements and does not work on menus. Use click instead.")
        }
        let what = target.map { L("Drag \(shown(from)) to \(shown($0))", "把 \(shown(from)) 拖到 \(shown($0))") }
            ?? L("Set \(shown(from)) to \(Int((fraction ?? 0) * 100))%", "把 \(shown(from)) 调到 \(Int((fraction ?? 0) * 100))%")

        /// Both ends, where the elements are now, and what lies there.
        func path() throws -> (points: [CGPoint], labels: String) {
            let start = center(from)
            let end = target.map { center($0) }
                ?? Self.sliderPoint(backend.frame(of: from.element) ?? from.frame, fraction: fraction ?? 0)
            return ([start, end], try checkPointBelongsToFrontmost(start) + " " + checkPointBelongsToFrontmost(end))
        }
        let labels = [from.label, target?.label ?? "", try path().labels].joined(separator: " ")
        // In Finder a drop moves files. "Bin" is the Trash in British English.
        let bin = target?.label.trimmingCharacters(in: .whitespaces).lowercased() == "bin"
        try await approve(what, risky: risky || bin || frontmostIsFinder() || Policy.looksRisky(labels))
        log(.action, what)
        try dragInFront(try path().points, drops: true)
        // Lists reorder and items move: look again first.
        return Outcome(text: "Dragged. Check the new snapshot for the result.", halt: true)
    }

    /// Where to release a slider: along its longer side, a little inside its ends, where the knob stops.
    static func sliderPoint(_ f: CGRect, fraction: Double) -> CGPoint {
        let t = CGFloat(fraction)
        func along(_ length: CGFloat) -> CGFloat {
            let inset = min(8, length / 4)
            return inset + t * (length - 2 * inset)
        }
        return f.width >= f.height ? CGPoint(x: f.minX + along(f.width), y: f.midY)
            : CGPoint(x: f.midX, y: f.maxY - along(f.height))
    }

    private func draw(_ args: JSON, risky: Bool) async throws -> Outcome {
        let shot = try usableScreenshot()
        let strokes = try (args["strokes"]?.array ?? []).map { stroke -> [CGPoint] in
            let points = try (stroke.array ?? []).map { pair -> CGPoint in
                guard let xy = pair.array, xy.count == 2, let x = xy[0].double, let y = xy[1].double,
                      let p = shot.pointInside(x: x, y: y)
                else { throw ToolError("Every point must be [x, y] inside the screenshot (\(shot.width)x\(shot.height))") }
                return p
            }
            guard points.count > 1 else { throw ToolError("Every stroke needs at least two points") }
            return points
        }
        let total = strokes.reduce(0) { $0 + $1.count }
        guard (1...Tools.maxStrokes).contains(strokes.count), total <= Tools.maxStrokePoints else {
            throw ToolError("draw takes 1 to \(Tools.maxStrokes) strokes and at most \(Tools.maxStrokePoints) points")
        }
        // While the button is down, the window it went down in gets all mouse events, so the two ends matter.
        func labels(_ stroke: [CGPoint]) throws -> String {
            try checkPointBelongsToFrontmost(stroke[0]) + " " + checkPointBelongsToFrontmost(stroke[stroke.count - 1])
        }
        var what = L("Draw \(strokes.count) strokes", "画 \(strokes.count) 笔")
        let planned = try strokes.map(labels)
        let touched = planned.filter(Policy.looksRisky).map { ScreenReader.truncate($0.trimmingCharacters(in: .whitespaces), 40) }
        if !touched.isEmpty { what += L(", touching ", "，会碰到 ") + touched.prefix(3).map { "\"\($0)\"" }.joined(separator: ", ") }
        try await approve(what, risky: risky || frontmostIsFinder() || !touched.isEmpty)
        log(.action, what)
        for (i, stroke) in strokes.enumerated() {
            do {
                try Task.checkCancellation()
                // A stroke can open a page or a dialog: check again where the next one goes.
                if i > 0 { try await guardStillFrontmost() }
                let now = try labels(stroke)
                guard now == planned[i] || !Policy.looksRisky(now) else {
                    throw ToolError("Something else is now where the next stroke would go.")
                }
                try dragInFront(stroke, drops: false)
            } catch let error as ToolError {
                throw ToolError("\(error.message) (\(i) of \(strokes.count) strokes were drawn before that.)")
            }
        }
        return Outcome(text: "Drew \(strokes.count) strokes. Take a screenshot to check the result.")
    }

    private func dragInFront(_ path: [CGPoint], drops: Bool) throws {
        guard let pid = currentPID(), pid == backend.lastPID else {
            throw ToolError("The app in front changed since the last snapshot. Wait for the new snapshot before acting.")
        }
        try backend.drag(along: path, drops: drops, stillInFront: { [weak self] in self?.currentPID() == pid })
    }

    private func usableScreenshot() throws -> Screenshot {
        guard let shot = lastScreenshot else { throw ToolError("Take a screenshot first.") }
        guard shot.pid == currentPID() else {
            throw ToolError("The screenshot is of a different app. Take a new screenshot first.")
        }
        return shot
    }

    private struct Declined: Error {
        let what: String
    }

    /// Asks the user to confirm a risky action. Throws if they decline, if the task was stopped while
    /// the dialog was open, or if the screen is no longer the one the action was planned against.
    /// `recheck: false` is for actions that don't send input to the app in front (opening a web address).
    private func approve(_ what: String, risky: Bool, recheck: Bool = true) async throws {
        guard risky else { return }
        askedToConfirm = true
        guard await host?.confirm(what) ?? false else { throw Declined(what: what) }
        guard recheck else { return }
        // The dialog took focus; wait until the target app is back in front, then check everything again.
        for _ in 0..<20 {
            if let pid = currentPID(), pid == backend.lastPID { break }
            try await Task.sleep(nanoseconds: 75_000_000)
        }
        try Task.checkCancellation()
        try guardFrontmost()
    }

    private func currentPID() -> pid_t? { backend.frontmostPID() }

    /// Refuses to send input unless the app (and web page) in front is the allowed one the latest
    /// snapshot showed. Fails closed when the frontmost app can't be determined.
    private func guardFrontmost() throws {
        guard let pid = currentPID() else { throw ToolError("Can't tell which app is in front; not acting.") }
        if pid == getpid() {
            throw ToolError("The DeepDive window is in front. Switch to the target app with open_app first.")
        }
        let app = backend.app(pid: pid)
        if let reason = policy.appBlockReason(bundleID: app?.bundleID, name: app?.name) {
            throw ToolError("Blocked: \(reason). You may not operate it.")
        }
        if let reason = consentBlockReason(app) { throw ToolError("Blocked: \(reason). You may not operate it.") }
        if FloatingPanel.hasKeyboardFocus {
            throw ToolError("The DeepDive panel has keyboard focus, so input would go there; not acting. Wait for the new snapshot.")
        }
        guard pid == backend.lastPID else {
            throw ToolError("The app in front changed since the last snapshot. Wait for the new snapshot before acting.")
        }
        if let expected = backend.lastPageKeys {
            let now = backend.pageURLs(pid: pid)
            for url in now {
                if let reason = policy.urlBlockReason(url) { throw ToolError("Blocked: \(reason). You may not operate it.") }
            }
            guard !now.isEmpty || expected.isEmpty else {
                throw ToolError(Self.pageNotConfirmed)
            }
            guard Set(now.map(Policy.pageKey)) == expected else {
                throw ToolError("The web page changed since the last snapshot. Wait for the new snapshot before acting.")
            }
        }
    }

    private static let pageNotConfirmed = "Couldn't confirm which page is open. Wait for the new snapshot before acting."

    /// `guardFrontmost` in the middle of an action. A page that is busy with what was just typed or drawn may not
    /// answer at once: ask a few times before giving up. Everything else stops the action right away.
    private func guardStillFrontmost() async throws {
        for _ in 0..<5 {
            do {
                return try guardFrontmost()
            } catch let error as ToolError where error.message == Self.pageNotConfirmed {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        try guardFrontmost()
    }

    /// Before any coordinate-based input: the point must be on the frontmost (allowed) app's window,
    /// not on DeepDive or a blocked app lying on top. Returns the label of the element there.
    @discardableResult
    private func checkPointBelongsToFrontmost(_ point: CGPoint) throws -> String {
        guard let (hit, owner) = backend.element(at: point) else {
            throw ToolError("Nothing to act on at that point.")
        }
        guard owner == currentPID(), owner != getpid() else {
            throw ToolError("That point is covered by another app's window; not acting.")
        }
        return hit.text
    }

    /// The element an action targets. Window ids (from the "Other windows" line) are only for focus_window.
    private func element(_ args: JSON, window: Bool = false) throws -> UIElementInfo {
        guard let id = args["element_id"]?.int else { throw ToolError("element_id is required") }
        guard let el = backend.elements[id] else {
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
    private static func isSearchField(_ info: ElementSummary) -> Bool {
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

    /// Why clicking this menu item needs confirmation, or nil: its shortcut is one that asks first
    /// (⌘⌫, ⌘O in Finder, launcher keys), or it sits in an "Open With" or "Services" submenu.
    private func menuItemRisk(_ item: ElementHandle) -> String? {
        let info = backend.menuItem(item)
        if let combo = info.shortcut {
            if Self.isDestructiveCombo(combo) { return L("same as \(combo)", "相当于 \(combo)") }
            if Self.isLauncherCombo(combo) { return L("same as \(combo)", "相当于 \(combo)") }
            if frontmostIsFinder(), Self.isOpenCombo(combo) { return L("opens a file in Finder", "在访达里打开文件") }
        }
        if let sub = info.parentTitles.first(where: Self.isRiskySubmenu) { return L("an item in the “\(sub)” menu", "「\(sub)」菜单里的项目") }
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

    /// A menu item that opens the selection, such as Finder's File → Open.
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

    private func frontmostIsFinder() -> Bool {
        backend.activeApp()?.bundleID == "com.apple.finder"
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

    /// An element for the status bar, dialogs and the log. What a field contains may have been typed, so the
    /// log file gets only its length.
    private func shown(_ el: UIElementInfo) -> String { Self.hidingValue(el.display) }

    static func hidingValue(_ display: String) -> String {
        guard let start = display.range(of: " value=\""), let end = display.range(of: "\"", options: .backwards),
              start.upperBound <= end.lowerBound else { return display }
        return display[..<start.upperBound] + LogPrivacy.typed(String(display[start.upperBound..<end.lowerBound])) + display[end.lowerBound...]
    }

    private func center(_ el: UIElementInfo) -> CGPoint {
        let f = backend.frame(of: el.element) ?? el.frame
        return CGPoint(x: f.midX, y: f.midY)
    }

    private func click(_ el: UIElementInfo, double: Bool) throws -> String {
        if el.role == "AXMenuBarItem", !double, backend.openMenu(el.element) { return "Opened menu \(el.display)." }
        let noPress: Set<String> = ["AXStaticText", "AXImage", "AXHeading", "AXTextField", "AXTextArea"]
        if !double, !noPress.contains(el.role), backend.press(el.element) { return "Pressed \(el.display)." }
        let p = center(el)
        try checkPointBelongsToFrontmost(p)
        backend.click(at: p, double: double)
        return "Clicked \(el.display)."
    }

    private func focus(_ el: UIElementInfo) async throws {
        if !backend.focus(el.element) {
            let p = center(el)
            try checkPointBelongsToFrontmost(p)
            backend.click(at: p, double: false)
        }
        try await Task.sleep(nanoseconds: 150_000_000)
    }

    private func openApp(_ appURL: URL, name: String) async throws -> String {
        let before = currentPID()
        try await backend.launch(appURL, name: name)
        // Wait until the app is in front.
        for _ in 0..<30 {
            try Task.checkCancellation()
            if let pid = currentPID(), pid != before { break }
            if let front = backend.activeApp()?.name,
               front.localizedCaseInsensitiveContains(name) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        await waitForUI(.afterOpeningApp)
        settledByAction = true
        try Task.checkCancellation()
        // Check what actually came to the front, in case the name resolved to something unexpected.
        if let pid = currentPID(), let app = backend.app(pid: pid),
           let reason = policy.appBlockReason(bundleID: app.bundleID, name: app.name)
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
