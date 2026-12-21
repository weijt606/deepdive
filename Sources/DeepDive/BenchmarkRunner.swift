import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// A task file the person chose and approved, with this run's placeholder values filled in.
struct BenchPlan {
    var suite: BenchSuite
    var fileName: String
    var fileHash: String
    var vars: BenchVars
}

/// Runs the developer benchmark inside the app, where the Accessibility permission lives.
///
/// It starts only from the app's own menu (AppModel.runBenchmark): the person picks a task file and sees
/// every task before anything runs. Each task runs in a fresh conversation through the normal agent, so the
/// blocklist and confirmations work as usual; the stop hotkey stops the whole run.
@MainActor
final class BenchmarkRunner {
    /// The only folder the benchmark writes to and clears. In the home folder (not Desktop or Documents),
    /// so checking files needs no extra permission.
    nonisolated static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("DeepDive-bench")
    /// Marks the folder as created by the benchmark; a folder without it is never touched.
    static let markerName = ".deepdive-bench"
    static let resultsFolder = FileLog.url.deletingLastPathComponent().appendingPathComponent("bench")

    private let plan: BenchPlan
    private let config: LLMConfig
    private let policy: Policy
    private weak var model: AppModel?

    init(plan: BenchPlan, config: LLMConfig, policy: Policy, model: AppModel) {
        self.plan = plan
        self.config = config
        self.policy = policy
        self.model = model
    }

    // MARK: - Choosing and confirming

    /// Asks for a task file, validates it and lists every task for confirmation. Nil if cancelled or invalid.
    static func chooseAndConfirm(policy: Policy) -> BenchPlan? {
        let panel = NSOpenPanel()
        panel.title = L("Choose a Benchmark Task File", "选择基准测试任务文件")
        panel.message = L("Choose a task file (for example bench/tasks.json in the repository). All tasks are listed first; nothing starts until you confirm.", "选择任务文件（例如仓库里的 bench/tasks.json）。选好后会先列出全部任务，确认后才开始。")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let suite: BenchSuite
        let data: Data
        do {
            data = try Data(contentsOf: url)
            suite = try BenchSuite.parse(data)
        } catch {
            showProblems([L("This task file cannot be read: \(error.localizedDescription)", "读不了这个任务文件：\(error.localizedDescription)")])
            return nil
        }
        let problems = BenchValidation.problems(suite, policy: policy)
        guard problems.isEmpty else {
            showProblems(problems)
            return nil
        }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(16)
        let plan = BenchPlan(suite: suite, fileName: url.lastPathComponent, fileHash: String(hash), vars: .random())
        return confirm(plan) ? plan : nil
    }

    private static func showProblems(_ problems: [String]) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("The task file has problems; nothing was started", "任务文件有问题，没有开始")
        alert.informativeText = problems.prefix(15).joined(separator: "\n") + (problems.count > 15 ? "\n…" : "")
        alert.runModal()
    }

    /// The full list of what will run. Cancel is the default.
    private static func confirm(_ plan: BenchPlan) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("Run the benchmark: \(plan.suite.tasks.count) tasks", "运行基准测试：\(plan.suite.tasks.count) 个任务")
        alert.informativeText = L("""
            DeepDive will really operate the apps below, one task after another, each in a new conversation. Please don't use the Mac during the run.
            The test folder ~/DeepDive-bench is emptied before each run (nothing else is touched).
            Risky actions ask you as usual; confirmations in “cancel tests” are declined automatically. Press ⌃⌥Esc to stop the whole run.
            Results hold only counts and times and go to ~/Library/Logs/DeepDive/bench/.
            """, """
            DeepDive 会依次真的操作下面这些应用，每个任务都是新对话。测试期间请不要用电脑。
            测试文件夹 ~/DeepDive-bench 每次运行前会清空（只动这个文件夹）。
            高风险操作照常弹窗请你确认；“取消测试”的确认会自动取消。按 ⌃⌥Esc 停止整轮测试。
            结果只记录次数和用时，写到 ~/Library/Logs/DeepDive/bench/。
            """)
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        text.isEditable = false
        text.font = .systemFont(ofSize: 11)
        text.string = listing(plan)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: L("Cancel", "取消"))  // default (Return) is the safe choice
        alert.addButton(withTitle: L("Start", "开始测试"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func listing(_ plan: BenchPlan) -> String {
        plan.suite.tasks.enumerated().map { i, raw in
            let t = plan.vars.apply(raw)
            var lines = [L("\(i + 1). \(t.id) (\(t.app), at most \(t.maxSteps) steps)\(t.isCancelTest ? " · cancel test" : "")", "\(i + 1). \(t.id)（\(t.app)，最多 \(t.maxSteps) 步）\(t.isCancelTest ? " · 取消测试" : "")"), "   " + t.task]
            if let note = t.setup?.note { lines.append(L("   Setup: ", "   准备：") + note) }
            for f in t.setup?.files ?? [] { lines.append(L("   Setup file: ~/DeepDive-bench/\(f.name)", "   准备文件：~/DeepDive-bench/\(f.name)")) }
            lines.append(L("   Check: ", "   检查：") + describe(t.check))
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    static func describe(_ check: BenchCheck) -> String {
        switch check.kind {
        case .screen:
            return L("On screen: ", "屏幕上有 ") + ((check.contains ?? []).map { L("“\($0)”", "“\($0)”") } + (check.regex.map { ["/\($0)/"] } ?? [])).joined(separator: L(", ", "、"))
        case .file:
            return L("File ", "文件 ") + (check.paths ?? []).joined(separator: L(" or ", " 或 ")) + (check.contains.map { L(", containing ", "，内容包含 ") + $0.joined(separator: L(", ", "、")) } ?? "")
        case .confirmation:
            return L("DeepDive asked for confirmation (declined automatically)", "DeepDive 弹出了确认（会自动取消）")
        case .manual:
            return L("You decide at the end: ", "最后由你判断：") + (check.instructions ?? "")
        }
    }

    // MARK: - Running

    /// Runs every task, asks about the manual checks and writes the results. Returns the results file.
    @discardableResult
    func run() async -> URL? {
        let started = Date()
        var results: [BenchResult] = []
        do {
            try Self.prepareFolder()
        } catch {
            model?.addLog(.error, L("The benchmark did not start: \(error.localizedDescription)", "基准测试没有开始：\(error.localizedDescription)"))
            return nil
        }
        let tasks = plan.suite.tasks.map(plan.vars.apply)
        for (i, task) in tasks.enumerated() {
            if Task.isCancelled {
                results.append(Self.notRun(task))
                continue
            }
            model?.benchProgress = L("Benchmark \(i + 1)/\(tasks.count) · \(task.id)", "基准测试 \(i + 1)/\(tasks.count) · \(task.id)")
            model?.addLog(.dim, L("Benchmark \(i + 1)/\(tasks.count): \(task.id)", "基准测试 \(i + 1)/\(tasks.count)：\(task.id)"))
            results.append(await runOne(task))
        }
        if !Task.isCancelled { askManual(tasks: tasks, results: &results) }

        let run = BenchRun(
            deepdiveVersion: DeepDive.version, model: config.model, providerHost: config.baseURL.host ?? "",
            macOS: Self.macOSVersion(), chip: Self.chip(), taskFile: plan.fileName, taskFileSHA256: plan.fileHash,
            startedAt: started, finishedAt: Date(), results: results)
        do {
            let url = try Self.write(run)
            let s = BenchSummary(results)
            model?.addLog(.warn, L("Benchmark finished: success rate \(BenchReport.percent(s.successRate)) (\(s.passed) passed). Results: \(url.path)", "基准测试结束：成功率 \(BenchReport.percent(s.successRate))（\(s.passed) 个通过）。结果：\(url.path)"))
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return url
        } catch {
            model?.addLog(.error, L("The benchmark results could not be written: \(error.localizedDescription)", "基准测试结果没能写入：\(error.localizedDescription)"))
            return nil
        }
    }

    private static func notRun(_ task: BenchTask) -> BenchResult {
        BenchResult(id: task.id, app: task.app, check: task.check.kind, status: .notRun, outcome: nil, steps: 0,
                    modelCalls: 0, seconds: 0, promptTokens: nil, completionTokens: nil, confirmations: 0, maxSteps: task.maxSteps)
    }

    private func runOne(_ task: BenchTask) async -> BenchResult {
        var result = Self.notRun(task)
        guard let model else { return result }
        do {
            try Self.writeSetupFiles(task.setup?.files ?? [])
        } catch {
            model.addLog(.error, L("\(task.id): the setup files could not be written: \(error.localizedDescription)", "\(task.id)：准备文件没能写入：\(error.localizedDescription)"))
            result.status = .error
            return result
        }
        // Every task starts from the same neutral place: Finder in front, a fresh conversation.
        await Self.bringToFront(bundleID: "com.apple.finder")
        let meter = UsageMeter()
        let client = LLMClient(config: config)
        client.meter = meter
        let host = BenchHost(model: model, declineAll: task.isCancelTest)
        let agent = Agent(client: client, policy: policy, host: host)
        agent.maxSteps = task.maxSteps
        // Per-app consent applies to benchmark tasks like to any other task: each one starts a new task.
        agent.consent = model.consentGate
        model.consentGate.beginTask()

        let started = Date()
        let outcome = await Self.drive(agent, task: task.task)
        result.seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
        result.outcome = "\(outcome)"
        result.steps = meter.toolCalls
        result.modelCalls = meter.modelCalls
        result.promptTokens = meter.promptTokens
        result.completionTokens = meter.completionTokens
        result.confirmations = host.confirmations

        if Task.isCancelled || outcome == .stopped {
            result.status = .stopped
        } else if outcome == .failed {
            result.status = .error
        } else {
            var screen: String?
            if task.check.kind == .screen, let id = task.bundleID {
                await Self.bringToFront(bundleID: id)
                // Held in memory for the check only; never logged or saved.
                screen = await Self.snapshot(policy: policy)
            }
            result.status = BenchEvaluation.evaluate(task.check, screen: screen, readFile: Self.readFile, confirmations: host.confirmations)
        }
        model.addLog(.dim, L("\(task.id): \(result.status.rawValue), \(result.steps) steps, \(String(format: "%.1f", result.seconds))s", "\(task.id)：\(result.status.rawValue)，\(result.steps) 步，\(String(format: "%.1f", result.seconds))s"))
        return result
    }

    /// Runs the agent off the main actor; cancelling the benchmark task cancels it.
    nonisolated private static func drive(_ agent: Agent, task: String) async -> RunOutcome {
        await agent.run(task: task)
    }

    nonisolated private static func snapshot(policy: Policy) async -> String? {
        let reader = ScreenReader(policy: policy)
        let snap = reader.snapshot()
        reader.restoreAccessibilityFlags()
        return snap.blockedReason == nil ? snap.text : nil
    }

    private static func bringToFront(bundleID: String) async {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        app.activate()
        for _ in 0..<10 {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    /// The person decides each manual check, after all tasks ran. L("Skip", "跳过") leaves it as manual.
    private func askManual(tasks: [BenchTask], results: inout [BenchResult]) {
        for (i, task) in tasks.enumerated() where results[i].status == .manual {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = L("Manual check: \(task.id) (\(task.app))", "手动检查：\(task.id)（\(task.app)）")
            alert.informativeText = (task.check.instructions ?? "") + L("\n\nTask: ", "\n\n任务：") + task.task
            alert.addButton(withTitle: L("Skip", "跳过"))
            alert.addButton(withTitle: L("Pass", "通过"))
            alert.addButton(withTitle: L("Fail", "未通过"))
            switch alert.runModal() {
            case .alertSecondButtonReturn: results[i].status = .pass
            case .alertThirdButtonReturn: results[i].status = .fail
            default: break
            }
        }
    }

    // MARK: - Files

    struct FolderInUse: LocalizedError {
        var errorDescription: String? {
            L("~/DeepDive-bench already exists but was not created by the benchmark, so it was left alone. Rename or move it, then try again.", "~/DeepDive-bench 已经存在，但不是基准测试建的，没有动它。请把它改名或移走后再试。")
        }
    }

    /// Empties and recreates the benchmark folder, but only if the benchmark created it.
    static func prepareFolder() throws {
        let fm = FileManager.default
        let marker = folder.appendingPathComponent(markerName)
        if fm.fileExists(atPath: folder.path) {
            guard fm.fileExists(atPath: marker.path) else { throw FolderInUse() }
            try fm.removeItem(at: folder)
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("Created by the DeepDive benchmark; emptied at the start of every run.\n".utf8).write(to: marker)
    }

    static func writeSetupFiles(_ files: [BenchSetupFile]) throws {
        for file in files where BenchValidation.isSafeRelativePath(file.name) && !file.name.contains("/") {
            let url = folder.appendingPathComponent(file.name)
            switch file.kind {
            case .text: try Data(file.text.utf8).write(to: url)
            case .image: try image(caption: file.text).write(to: url)
            }
        }
    }

    /// A small PNG with a caption, for tasks that open an image.
    static func image(caption: String) throws -> Data {
        let size = NSSize(width: 480, height: 240)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.systemTeal.setFill()
        NSRect(origin: .zero, size: size).fill()
        (caption as NSString).draw(at: NSPoint(x: 24, y: 100), withAttributes: [
            .font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: NSColor.white,
        ])
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        return png
    }

    /// nil: missing; .some(nil): exists but isn't readable text (a folder, an image).
    nonisolated static func readFile(_ path: String) -> String?? {
        guard BenchValidation.isSafeRelativePath(path) else { return nil }
        let url = folder.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return .some(nil) }
        if url.pathExtension.lowercased() == "rtf",
           let text = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) {
            return .some(text.string)
        }
        return .some(String(data: data, encoding: .utf8))
    }

    static func write(_ run: BenchRun) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: resultsFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let base = resultsFolder.appendingPathComponent(f.string(from: run.startedAt))
        let json = base.appendingPathExtension("json")
        try BenchRun.encoder.encode(run).write(to: json)
        let md = base.appendingPathExtension("md")
        try Data(BenchReport.markdown(run).utf8).write(to: md)
        for url in [json, md] { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        return json
    }

    static func macOSVersion() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static func chip() -> String? {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

/// Passes the agent's messages and questions to the app as usual, counting confirmations. In a
/// cancel-at-confirmation test every confirmation is declined without asking; nothing is ever approved here.
@MainActor
final class BenchHost: AgentHost {
    private weak var model: AppModel?
    private let declineAll: Bool
    private(set) var confirmations = 0

    init(model: AppModel, declineAll: Bool) {
        self.model = model
        self.declineAll = declineAll
    }

    nonisolated func log(_ kind: LogKind, _ text: String) {
        Task { @MainActor in self.model?.addLog(kind, text) }
    }

    nonisolated func showThought(_ text: String) {
        Task { @MainActor in self.model?.showThought(text) }
    }

    func confirm(_ what: String) async -> Bool {
        confirmations += 1
        if declineAll {
            model?.addLog(.warn, L("Cancel test: declined “\(what)” automatically, as expected", "取消测试：按预期自动取消了“\(what)”"))
            return false
        }
        return await model?.confirm(what) ?? false
    }

    func ask(_ question: String) async -> String? {
        await model?.ask(question)
    }
}
