import AppKit
import ApplicationServices
import SwiftUI

struct LogEntry: Identifiable {
    let id = UUID()
    let kind: LogKind
    let text: String
    var viaVoice = false
}

/// Appends actions and messages (never screen snapshots) to ~/Library/Logs/DeepDive/deepdive.log.
enum FileLog {
    private static let queue = DispatchQueue(label: "deepdive.log")
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DeepDive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("deepdive.log")
    }()

    static func write(_ kind: LogKind, _ text: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) [\(kind)] \(text)\n"
        queue.async {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        }
    }
}

/// The overall state, shown in the window header and the menu bar icon.
enum Activity: Equatable {
    case setupNeeded, ready, listening, working
}

@MainActor
final class AppModel: ObservableObject, AgentHost {
    @Published var entries: [LogEntry] = []
    @Published var input = ""
    @Published private(set) var running = false
    @Published private(set) var listening = false
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var setup: [SetupItem] = []
    @Published var hud: HUDState = .hidden
    @Published private(set) var level: Float = 0
    @Published var language: String {
        didSet { languageChanged() }
    }

    let voice: VoiceSettings
    let modelName: String
    private let vision: Bool
    private var agent: Agent?
    private var current: Task<RunOutcome, Never>?
    private var hotkeyInstalled = false
    private var setupTimer: Timer?
    /// After a fix button, keep checking for a while even for optional items (a model download, say).
    private var watchSetupUntil = Date.distantPast
    private var hudController: HUDController?
    /// The app the user was in before switching to DeepDive; tasks run against it.
    private var lastOtherApp: NSRunningApplication?

    // Voice
    private enum ListenPhase { case idle, starting, listening, finishing }
    private var phase = ListenPhase.idle
    private let speech = SpeechInput()
    private var speaker: Speaker
    /// Whether status lines are spoken for the running task.
    private var speakingTask = false
    /// A new instruction waiting for the interrupted task to wind down.
    private var pendingInterrupt: (text: String, viaVoice: Bool)?
    /// Set when speaking stopped the running task; the next spoken task then continues it.
    private var stoppedForVoice = false
    private var listenID = 0
    private var beginID = 0
    private var hudID = 0
    /// The last result and error of the running task, for the status bar.
    private var lastSuccess: String?
    private var lastError: String?

    var activity: Activity {
        if setup.contains(where: { $0.required && !$0.ok }) { return .setupNeeded }
        if listening || phase == .starting { return .listening }
        if running { return .working }
        return .ready
    }

    var voiceReady: Bool {
        voice.enabled && !setup.contains { [.microphone, .speech, .voiceModel].contains($0.kind) && !$0.ok }
    }

    var canRun: Bool { agent != nil && trusted }

    /// `preview` builds the model without hotkeys, permission prompts or the status bar (for UI snapshots).
    init(preview: Bool = false) {
        voice = VoiceSettings.load()
        language = voice.language
        speaker = Speaker(chinese: voice.chinese)
        let config = LLMConfig.load()
        modelName = config.map { $0.model.split(separator: "/").last.map(String.init) ?? $0.model } ?? "未配置"
        vision = config?.vision ?? false
        if let config {
            agent = Agent(client: LLMClient(config: config), policy: Policy.load(), host: nil)
        }
        guard !preview else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            lastOtherApp = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid()
            else { return }
            MainActor.assumeIsolated { self?.lastOtherApp = app }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSetup() }
        }
        Stopper.shared.onStop = { [weak self] in
            Task { @MainActor in
                // Stop means stop: drop any instruction queued behind the cancelled task.
                self?.pendingInterrupt = nil
                self?.stoppedForVoice = false
                self?.addLog(.warn, "收到停止指令，正在停止…")
            }
        }
        Stopper.shared.onTalk = { [weak self] event in
            MainActor.assumeIsolated { self?.talkKey(event) }
        }
        agent?.host = self
        hudController = HUDController(model: self)
        refreshSetup()
        // Ask for Accessibility once at launch: nothing works without it.
        if !trusted { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
    }

    #if DEBUG
    /// Puts the model into a given state for UI snapshots.
    func preview(entries: [LogEntry] = [], setup: [SetupItem] = [], running: Bool = false, listening: Bool = false,
                 trusted: Bool = true, hud: HUDState = .hidden, level: Float = 0) {
        self.entries = entries
        self.setup = setup
        self.running = running
        self.listening = listening
        self.trusted = trusted
        self.hud = hud
        self.level = level
    }
    #endif

    // MARK: - Setup

    func refreshSetup() {
        trusted = AXIsProcessTrusted()
        let items = Setup.items(apiKey: agent != nil, voice: voice.enabled, language: language, vision: vision)
        if items != setup { setup = items }
        if trusted, !hotkeyInstalled {
            hotkeyInstalled = Stopper.shared.installHotkey(talkKey: voice.talkKey)
            if !hotkeyInstalled { addLog(.warn, "全局快捷键没装上：请用窗口里的按钮说话和停止。") }
        }
        // Keep checking while something is missing, so the checklist updates as soon as the user grants it.
        let missing = items.contains { $0.required && !$0.ok }
            || (Date() < watchSetupUntil && items.contains { !$0.ok })
        if missing, setupTimer == nil {
            setupTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSetup() }
            }
        } else if !missing {
            setupTimer?.invalidate()
            setupTimer = nil
        }
    }

    func fix(_ kind: SetupItem.Kind) {
        watchSetupUntil = Date().addingTimeInterval(10 * 60)
        Task {
            await Setup.fix(kind)
            refreshSetup()
        }
    }

    /// Forgets the 🌐 pick, so DEEPDIVE_VOICE_LANG or the system language applies again.
    func resetLanguage() {
        UserDefaults.standard.removeObject(forKey: VoiceSettings.languageDefaultsKey)
        language = VoiceSettings.load().language
        UserDefaults.standard.removeObject(forKey: VoiceSettings.languageDefaultsKey)
    }

    private func languageChanged() {
        UserDefaults.standard.set(language, forKey: VoiceSettings.languageDefaultsKey)
        speaker = Speaker(chinese: language.lowercased().hasPrefix("zh"))
        refreshSetup()
    }

    // MARK: - Running tasks

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        start(text, viaVoice: false)
    }

    func clearConversation() {
        guard !running else { return }
        agent?.reset()
        entries.removeAll()
    }

    /// Runs a task. If one is already running, it is cancelled and the new instruction continues the conversation.
    private func start(_ text: String, viaVoice: Bool, interrupting: Bool = false) {
        guard let agent else { return flash(.failed("还没有配置 API key"), seconds: 4) }
        let interrupting = interrupting || stoppedForVoice
        stoppedForVoice = false
        guard trusted else {
            addLog(.error, "还没有辅助功能权限：请先在上方的设置检查里允许。")
            return flash(.failed("还没有辅助功能权限"), seconds: 4)
        }
        if running {
            if let earlier = pendingInterrupt {
                // Both instructions arrived before the old task stopped: keep both, in order.
                pendingInterrupt = (earlier.text + "\n" + text, earlier.viaVoice || viaVoice)
            } else {
                pendingInterrupt = (text, viaVoice)
            }
            addLog(.warn, "打断当前任务，改做新指令…")
            current?.cancel()
            return
        }
        entries.append(LogEntry(kind: .user, text: text, viaVoice: viaVoice))
        FileLog.write(.user, (viaVoice ? "🎙 " : "") + text)
        running = true
        lastSuccess = nil
        lastError = nil
        show(.thinking)
        speakingTask = voice.speak == .on || (voice.speak == .auto && viaVoice)
        if speakingTask { speaker.say(.ok) }
        handOffFocus()
        let task = Task.detached { [agent] in
            await Self.waitUntilNotFrontmost()
            return await agent.run(task: text, interrupting: interrupting)
        }
        current = task
        Stopper.shared.track(task)
        Task {
            let outcome = await task.value
            self.running = false
            self.current = nil
            Stopper.shared.untrack()
            if let next = self.pendingInterrupt {
                self.pendingInterrupt = nil
                self.start(next.text, viaVoice: next.viaVoice, interrupting: true)
                return
            }
            // While the user is talking, the status bar belongs to the microphone.
            guard self.phase == .idle else { return }
            if self.speakingTask { self.speaker.say(Self.phrase(for: outcome)) }
            switch outcome {
            case .finished: self.flash(.done(Self.oneLine(self.lastSuccess ?? "完成")), seconds: 5)
            case .stopped: self.flash(.hint("已停止"), seconds: 2)
            case .failed: self.flash(.failed(Self.oneLine(self.lastError ?? "出错了，请看 DeepDive 窗口")), seconds: 6)
            case .outOfSteps: self.flash(.failed("步数用完了，先停在这里"), seconds: 5)
            }
        }
    }

    func stop() {
        pendingInterrupt = nil
        stoppedForVoice = false
        Stopper.shared.stop()
    }

    nonisolated static func phrase(for outcome: RunOutcome) -> Speaker.Phrase {
        switch outcome {
        case .finished: .done
        case .stopped: .stopped
        case .failed: .failed
        case .outOfSteps: .outOfSteps
        }
    }

    /// First line of a message, shortened for the status bar.
    nonisolated static func oneLine(_ text: String, limit: Int = 90) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return first.count > limit ? String(first.prefix(limit - 1)) + "…" : first
    }

    /// Brings back the app the user was using, so the agent sees and operates that instead of this window.
    private func handOffFocus() {
        if let app = lastOtherApp, !app.isTerminated {
            app.activate()
        } else {
            NSApp.deactivate()
        }
    }

    /// Waits (up to 1.5s) until another app is in front.
    nonisolated private static func waitUntilNotFrontmost() async {
        for _ in 0..<15 {
            if let pid = ScreenReader.frontmostPID(), pid != getpid() { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    /// Debug: shows what the model would see for the frontmost window (with the blocklist applied).
    func dumpScreen() {
        guard trusted else { return addLog(.error, "还没有辅助功能权限。") }
        addLog(.dim, "3 秒后读取最前方的窗口，请切换到目标应用…")
        flash(.hint("3 秒后读取最前方的窗口，请切换到目标应用"), seconds: 3)
        handOffFocus()
        Task.detached {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let start = Date()
            let snap = ScreenReader(policy: Policy.load()).snapshot()
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            await MainActor.run {
                // Shown in the window only; screen content never goes to the log file.
                self.entries.append(LogEntry(kind: .info, text: snap.text))
                self.addLog(.dim, "读取用时 \(ms)ms，\(snap.text.count) 字符；这段内容不写入日志文件")
            }
        }
    }

    // MARK: - Status bar

    private func show(_ state: HUDState) {
        hudID += 1
        hud = state
    }

    /// Shows a state, then hides the bar unless something else replaced it meanwhile.
    private func flash(_ state: HUDState, seconds: Double) {
        show(state)
        let id = hudID
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if hudID == id { hud = .hidden }
        }
    }

    // MARK: - Voice

    private func talkKey(_ event: TalkKeyDetector.Event) {
        switch event {
        case .begin: beginListening(confirmHold: true)
        case .end: endListening(send: true)
        case .cancel: endListening(send: false)
        case .tap:
            endListening(send: false)
            if voice.enabled, !running { flash(.hint("按住\(voice.talkKeyName) 不放，说完再松开"), seconds: 2.5) }
        }
    }

    /// The microphone button: click to start, click again to send.
    func toggleListening() {
        if phase == .idle { beginListening() } else { endListening(send: true) }
    }

    /// With `confirmHold`, the microphone only turns on once the key has been held briefly, so using the key
    /// as a modifier (special characters, Option-click) never starts recording.
    private func beginListening(confirmHold: Bool = false) {
        guard voice.enabled, phase == .idle else { return }
        guard canRun else {
            if !confirmHold { flash(.failed(agent == nil ? "还没有配置 API key" : "还没有辅助功能权限"), seconds: 3) }
            return
        }
        phase = .starting
        beginID += 1
        let id = beginID
        Task {
            if confirmHold {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard phase == .starting, beginID == id else { return }
            }
            speaker.stop()
            show(.listening(""))
            if let problem = await SpeechInput.authorize() {
                phase = .idle
                refreshSetup()
                addLog(.error, problem)
                flash(.failed(problem.hasPrefix("没有麦克风") ? "没有麦克风权限" : "没有语音识别权限"), seconds: 5)
                return
            }
            // Released (or pressed again) while permissions were being checked.
            guard phase == .starting, beginID == id else { return }
            do {
                try speech.start(
                    language: language,
                    // The closures are released when the recording ends, so capturing self strongly is fine.
                    onPartial: { text in
                        guard self.phase == .listening else { return }
                        self.show(.listening(text))
                    },
                    onLevel: { level in self.level = level })
                phase = .listening
                listening = true
                listenID += 1
                pauseRunningTaskWhileTalking(listenID)
                stopListeningAfterLimit(listenID)
            } catch {
                phase = .idle
                refreshSetup()
                addLog(.error, error.localizedDescription)
                flash(.failed((error as? SpeechInput.Failure)?.short ?? error.localizedDescription), seconds: 5)
            }
        }
    }

    /// Speaking to DeepDive stops what it is doing, once the key has clearly been held (not a tap or a shortcut).
    private func pauseRunningTaskWhileTalking(_ id: Int) {
        Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard phase == .listening, listenID == id, running, let current else { return }
            stoppedForVoice = true
            addLog(.warn, "你在说话，先停下当前任务…")
            current.cancel()
        }
    }

    /// A recording never runs longer than a minute, even if the 🎙 button was left on or a key release was missed.
    private func stopListeningAfterLimit(_ id: Int) {
        Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard phase == .listening, listenID == id else { return }
            endListening(send: true)
        }
    }

    private func endListening(send: Bool) {
        switch phase {
        case .idle, .finishing:
            return
        case .starting:
            phase = .idle
            if case .listening = hud { show(.hidden) }
            return
        case .listening:
            break
        }
        phase = .finishing
        listening = false
        level = 0
        guard send else {
            stoppedForVoice = false
            speech.cancel()
            phase = .idle
            flash(.hint("已取消"), seconds: 1.2)
            return
        }
        if case .listening(let heard) = hud { show(.recognizing(heard)) } else { show(.recognizing("")) }
        Task {
            let text = await speech.finish()
            phase = .idle
            guard !text.isEmpty else {
                stoppedForVoice = false
                addLog(.dim, "没听清，请再说一次。")
                flash(.hint("没听清，请再说一次"), seconds: 2.5)
                if voice.speak != .off { speaker.say(.notHeard) }
                return
            }
            start(text, viaVoice: true)
        }
    }

    // MARK: - AgentHost

    nonisolated func log(_ kind: LogKind, _ text: String) {
        Task { @MainActor in self.addLog(kind, text) }
    }

    func addLog(_ kind: LogKind, _ text: String) {
        FileLog.write(kind, text)
        let mayUpdateBar = running && phase == .idle
        switch kind {
        case .thinking:
            if mayUpdateBar { show(.thinking) }
            return
        case .timing:
            return
        case .action:
            if mayUpdateBar { show(.acting(text)) }
        case .success:
            lastSuccess = text
        case .error:
            lastError = text
        default:
            break
        }
        entries.append(LogEntry(kind: kind, text: text))
        if entries.count > 500 { entries.removeFirst(entries.count - 500) }
    }

    nonisolated func confirm(_ what: String) async -> Bool {
        await MainActor.run {
            if speakingTask { speaker.say(.needConfirm) }
            show(.waiting("需要你确认：\(Self.oneLine(what, limit: 60))"))
            let previous = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "DeepDive 需要你确认"
            alert.informativeText = "即将执行：\(what)"
            alert.addButton(withTitle: "取消")  // default (Return) is the safe choice
            alert.addButton(withTitle: "执行")
            let approved = alert.runModal() == .alertSecondButtonReturn
            addLog(approved ? .dim : .warn, approved ? "已确认：\(what)" : "已取消：\(what)")
            show(.thinking)
            restore(previous)
            return approved
        }
    }

    nonisolated func ask(_ question: String) async -> String? {
        await MainActor.run {
            if speakingTask { speaker.say(.question) }
            show(.waiting("DeepDive 有个问题要问你"))
            let previous = NSWorkspace.shared.frontmostApplication
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "DeepDive 想问你"
            alert.informativeText = question + "\n\n⚠️ 这个问题是模型写的，你的回答会发给模型服务商。不要在这里输入密码、验证码或其他机密信息。"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            alert.accessoryView = field
            alert.addButton(withTitle: "回答")
            alert.addButton(withTitle: "跳过")
            alert.window.initialFirstResponder = field
            let answered = alert.runModal() == .alertFirstButtonReturn
            show(.thinking)
            restore(previous)
            return answered ? field.stringValue : nil
        }
    }

    private func restore(_ app: NSRunningApplication?) {
        if let app, app.processIdentifier != getpid() {
            app.activate()
        } else {
            NSApp.deactivate()
        }
    }
}
