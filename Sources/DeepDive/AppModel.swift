import AppKit
import ApplicationServices
import AVFoundation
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
        guard let text = LogPrivacy.forFile(kind, text) else { return }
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

/// What the log file may keep. The window shows everything; the file keeps your tasks, the actions
/// (with the labels of what was clicked) and errors, with secrets redacted. Text typed for you, the
/// model's reasoning, questions and summaries, and raw API replies stay out of it.
enum LogPrivacy {
    /// Marks text typed into an app, so the log file can replace it with its length. The marker is invisible.
    static let marker: Character = "\u{2063}"

    static func typed(_ text: String) -> String {
        "\(marker)\(text.filter { $0 != marker })\(marker)"
    }

    static func forFile(_ kind: LogKind, _ text: String) -> String? {
        switch kind {
        case .dim: return nil
        case .info: return L("(The model asked you a question; its text is not logged)", "（模型向你提了一个问题，内容不写入日志）")
        case .success: return L("Done (the summary is not logged)", "完成（总结不写入日志）")
        default: break
        }
        var s = text
        if let r = s.range(of: APIError.rawReplyMark) { s = String(s[..<r.lowerBound]) }
        s = hideTyped(s)
        return Policy.redact(s)
    }

    static func hideTyped(_ text: String) -> String {
        var out = "", inside = false, count = 0
        for ch in text {
            if ch == marker {
                if inside { out += L("(\(count) characters)", "（\(count) 个字符）") }
                inside.toggle()
                count = 0
            } else if inside {
                count += 1
            } else {
                out.append(ch)
            }
        }
        if inside { out += L("(\(count) characters)", "（\(count) 个字符）") }
        return out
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
    /// The model's reply so far while it is thinking, shown in the status bar. Never written to the log file.
    @Published private(set) var thought = ""
    let waveform = Waveform()
    @Published var language: String {
        didSet { languageChanged() }
    }

    let voice: VoiceSettings
    @Published private(set) var modelName = L("Not set", "未设置")
    @Published private(set) var apiConfig: LLMConfig?
    @Published private(set) var apiSource: LLMConfig.Source?
    @Published var showSettings = false
    @Published var showHistory = false
    @Published var showPrivacy = false
    @Published var showSkills = false
    @Published var showSaveSkill = false
    let skills: SkillStore
    /// The task that just finished, if it can be saved as a skill. It holds typed text: in memory only.
    @Published private(set) var skillDraft: SkillDraft?
    /// The task field of the menu bar panel (separate from the window's).
    @Published var panelInput = ""
    let history: TaskHistory
    let consentStore = ConsentStore()
    let consentGate: ConsentGate
    private(set) var panel: PanelController?
    /// Opens (or reopens) the main window; set by the SwiftUI scene.
    var openMainWindow: (() -> Void)?
    /// Model steps of the running task, for the history.
    private var taskSteps = 0
    private var vision = false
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
    /// Whether the running task was spoken, so a risky action may be confirmed by voice (if turned on).
    private var spokenTask = false
    /// A new instruction waiting for the interrupted task to wind down.
    private var pendingInterrupt: (text: String, viaVoice: Bool)?
    /// Set when speaking stopped the running task; the next spoken task then continues it.
    private var stoppedForVoice = false
    /// True while a risky action is being confirmed by voice; the talk key waits until it is over.
    private var confirmingByVoice = false
    private var listenID = 0
    private var beginID = 0
    private var hudID = 0
    /// The last result and error of the running task, for the status bar.
    private var lastSuccess: String?
    private var lastError: String?
    /// Set while the developer benchmark runs (see BenchmarkRunner); `running` is set too.
    private(set) var benchmarking = false
    /// The benchmark's progress, shown in the window.
    @Published var benchProgress: String?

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
        history = TaskHistory(fileURL: preview ? nil : TaskHistory.defaultURL)
        skills = SkillStore(folder: preview ? nil : SkillStore.defaultFolder)
        consentGate = ConsentGate(store: consentStore)
        guard !preview else { return }
        consentGate.ask = { [weak self] request in
            guard let self else { return nil }
            return await self.askConsent(request)
        }
        loadAPI()
        // First start: nothing to talk to yet, so open the settings right away.
        if agent == nil { showSettings = true }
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
        NotificationCenter.default.addObserver(
            forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.speaker.reloadVoice() }
        }
        Stopper.shared.onStop = { [weak self] in
            Task { @MainActor in
                // Stop means stop: drop any instruction queued behind the cancelled task.
                self?.pendingInterrupt = nil
                self?.stoppedForVoice = false
                self?.addLog(.warn, L("Stop requested, stopping…", "收到停止指令，正在停止…"))
            }
        }
        Stopper.shared.onIdleStop = { [weak self] in
            MainActor.assumeIsolated { self?.dismissMessage() }
        }
        Stopper.shared.onTalk = { [weak self] event in
            MainActor.assumeIsolated { self?.talkKey(event) }
        }
        // SwiftUI creates this model in the middle of an update of its own. Giving a window its SwiftUI content
        // in there crashes at launch in builds made with the macOS 26 SDK, so the panels wait for that to end.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hudController = HUDController(model: self)
                self.panel = PanelController(model: self)
            }
        }
        refreshSetup()
        if voice.enabled { speech.warmUp(language: language) }
        // Ask for Accessibility once at launch: nothing works without it.
        if !trusted { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
    }

    #if DEBUG
    /// Puts the model into a given state for UI snapshots.
    func preview(entries: [LogEntry] = [], setup: [SetupItem] = [], running: Bool = false, listening: Bool = false,
                 trusted: Bool = true, hud: HUDState = .hidden, level: Float = 0, thought: String = "") {
        self.entries = entries
        self.setup = setup
        self.running = running
        self.listening = listening
        self.trusted = trusted
        self.hud = hud
        waveform.preview(level: level)
        self.thought = thought
        modelName = "DeepSeek-V4.1-Flash"
    }
    #endif

    // MARK: - Setup

    func refreshSetup() {
        trusted = AXIsProcessTrusted()
        let items = Setup.items(apiKey: agent != nil, voice: voice.enabled, language: language, vision: vision)
        if items != setup { setup = items }
        // Looking for a downloadable speech model takes a moment; the list is updated when the answer is new.
        if voice.enabled {
            let language = language
            Task { if await SpeechModels.shared.refresh(language), language == self.language { refreshSetup() } }
        }
        if trusted, !hotkeyInstalled {
            hotkeyInstalled = Stopper.shared.installHotkey(talkKey: voice.talkKey)
            if !hotkeyInstalled { addLog(.warn, L("The global hotkeys could not be installed. Use the buttons in the window to talk and stop.", "全局快捷键没装上：请用窗口里的按钮说话和停止。")) }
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

    /// Reads the model settings (environment, app settings, config file) and builds a fresh agent.
    private func loadAPI() {
        let config = LLMConfig.load()
        apiConfig = config
        apiSource = LLMConfig.source()
        modelName = config.map { $0.model.split(separator: "/").last.map(String.init) ?? $0.model } ?? L("Not set", "未设置")
        vision = config?.vision ?? false
        agent = config.map { Agent(client: LLMClient(config: $0), policy: Policy.load(), host: self) }
        agent?.consent = consentGate
    }

    /// Saves the settings panel: the key goes to the Keychain, the rest to the app's preferences.
    /// Returns an error message, or nil on success. Takes effect right away (the conversation starts over).
    func saveAPISettings(_ config: LLMConfig) -> String? {
        guard !running else { return L("A task is running. Save when it has finished.", "任务执行中，等它结束再保存。") }
        guard Keychain.setAPIKey(config.apiKey) else { return L("The key could not be saved to the Keychain. Please try again.", "没能把 key 存进钥匙串，请重试。") }
        SavedAPISettings(baseURL: config.baseURL.absoluteString, model: config.model, vision: config.vision).save()
        loadAPI()
        refreshSetup()
        addLog(.dim, L("Switched to \(modelName).", "已切换到 \(modelName)。"))
        return nil
    }

    /// Deletes the key from the Keychain and the saved model settings; the config file, if any, applies again.
    func clearAPISettings() {
        guard !running else { return }
        SavedAPISettings.remove()
        loadAPI()
        refreshSetup()
        addLog(.dim, L("The API key and model settings saved in the app were deleted.", "已删除 App 里保存的 API key 和模型设置。"))
    }

    func fix(_ kind: SetupItem.Kind) {
        if kind == .apiKey {
            showSettings = true
            return
        }
        if kind == .voiceModel, SpeechModels.shared.state(language) == .downloadable { return downloadSpeechModel() }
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

    /// Whether the replies are spoken in Chinese; they follow the speech recognition language.
    var repliesInChinese: Bool { language.lowercased().hasPrefix("zh") }

    /// The voice picked for the replies ("" for automatic). Speaks a sample when changed.
    var replyVoice: String {
        get { UserDefaults.standard.string(forKey: ReplyVoice.defaultsKey(chinese: repliesInChinese)) ?? "" }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue.isEmpty ? nil : newValue, forKey: ReplyVoice.defaultsKey(chinese: repliesInChinese))
            speaker.reloadVoice()
            testReplyVoice()
        }
    }

    func testReplyVoice() {
        // Never into an open microphone.
        guard phase == .idle, !confirmingByVoice else { return }
        speaker.say(.sample)
    }

    /// Downloads the speech model for the current language after a click on Download.
    private func downloadSpeechModel() {
        let language = language, name = VoiceSettings.languageName(language)
        Task {
            do {
                try await SpeechModels.shared.download(language) { self.refreshSetup() }
                if SpeechModels.shared.state(language) == .installed {
                    addLog(.dim, L("The speech model for \(name) is ready.", "\(name)语音模型已就绪。"))
                }
            } catch {
                addLog(.error, L("The speech model could not be downloaded: \(error.localizedDescription)", "语音模型下载失败：\(error.localizedDescription)"))
            }
            refreshSetup()
        }
    }

    private func languageChanged() {
        UserDefaults.standard.set(language, forKey: VoiceSettings.languageDefaultsKey)
        speaker = Speaker(chinese: language.lowercased().hasPrefix("zh"))
        refreshSetup()
        if voice.enabled { speech.warmUp(language: language) }
    }

    // MARK: - Running tasks

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input = ""
        start(text, viaVoice: false)
    }

    /// The menu bar panel's task field: gives keyboard focus back to the app in front, then runs the task.
    func submitFromPanel() {
        let text = panelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        panelInput = ""
        panel?.releaseFocus()
        start(text, viaVoice: false)
    }

    func clearConversation() {
        guard !running else { return }
        agent?.reset()
        entries.removeAll()
        skillDraft = nil
    }

    /// Runs a saved skill. Started only by a click in the Skills list.
    func run(_ skill: Skill, values: [String: String]) {
        guard !running else { return }
        // The values are typed text, so the history and the log get the name only.
        start(L("Skill: \(skill.name)", "技能：\(skill.name)"), viaVoice: false, skill: (skill, values))
    }

    /// Runs a task. If one is already running, it is cancelled and the new instruction continues the conversation.
    private func start(_ text: String, viaVoice: Bool, interrupting: Bool = false, skill: (skill: Skill, values: [String: String])? = nil) {
        guard let agent else { return flash(.failed(L("No API key set up yet", "还没有配置 API key")), seconds: 4) }
        guard !benchmarking else {
            addLog(.warn, L("The benchmark is running. Press ⌃⌥Esc to stop it before you enter a task.", "基准测试正在运行，按 ⌃⌥Esc 停止后再输入任务。"))
            return flash(.failed(L("The benchmark is running", "基准测试正在运行")), seconds: 3)
        }
        let interrupting = interrupting || stoppedForVoice
        stoppedForVoice = false
        guard trusted else {
            addLog(.error, L("No Accessibility permission yet: allow it in the setup list above first.", "还没有辅助功能权限：请先在上方的设置检查里允许。"))
            return flash(.failed(L("No Accessibility permission yet", "还没有辅助功能权限")), seconds: 4)
        }
        if running {
            if let earlier = pendingInterrupt {
                // Both instructions arrived before the old task stopped: keep both, in order.
                pendingInterrupt = (earlier.text + "\n" + text, earlier.viaVoice || viaVoice)
            } else {
                pendingInterrupt = (text, viaVoice)
            }
            addLog(.warn, L("Interrupting the current task for the new one…", "打断当前任务，改做新指令…"))
            current?.cancel()
            return
        }
        entries.append(LogEntry(kind: .user, text: text, viaVoice: viaVoice))
        FileLog.write(.user, (viaVoice ? "🎙 " : "") + text)
        // "不允许" lasts for one task; an instruction that interrupts it continues the same task.
        if !interrupting { consentGate.beginTask() }
        let started = Date()
        taskSteps = 0
        skillDraft = nil
        running = true
        lastSuccess = nil
        lastError = nil
        show(.thinking)
        speakingTask = voice.speak == .on || (voice.speak == .auto && viaVoice)
        spokenTask = viaVoice
        if speakingTask { speaker.say(.ok) }
        handOffFocus()
        let task = Task.detached { [agent] in
            await Self.waitUntilNotFrontmost()
            if let skill { return await agent.run(skill: skill.skill, values: skill.values) }
            return await agent.run(task: text, interrupting: interrupting)
        }
        current = task
        Stopper.shared.track(task)
        Task {
            let outcome = await task.value
            self.taskSteps += agent.replayedSteps
            self.running = false
            self.current = nil
            Stopper.shared.untrack()
            self.recordHistory(text, viaVoice: viaVoice, started: started, outcome: outcome,
                               interrupted: self.pendingInterrupt != nil || self.stoppedForVoice)
            if let next = self.pendingInterrupt {
                self.pendingInterrupt = nil
                self.start(next.text, viaVoice: next.viaVoice, interrupting: true)
                return
            }
            if outcome == .finished, let draft = agent.recording, draft.isWorthSaving { self.skillDraft = draft }
            // While the user is talking, the status bar belongs to the microphone.
            guard self.phase == .idle else { return }
            if self.speakingTask { self.speaker.say(Self.phrase(for: outcome)) }
            switch outcome {
            case .finished:
                let reply = Self.reply(self.lastSuccess ?? "")
                self.flash(.done(reply), seconds: Self.readingTime(reply))
            case .stopped: self.flash(.hint(L("Stopped", "已停止")), seconds: 2)
            case .failed: self.flash(.failed(Self.oneLine(self.lastError ?? L("Something went wrong, see the DeepDive window", "出错了，请看 DeepDive 窗口"))), seconds: 6)
            case .outOfSteps: self.flash(.failed(L("Out of steps, stopping here", "步数用完了，先停在这里")), seconds: 5)
            }
        }
    }

    /// Adds the finished task to the local history (unless turned off). Never screen content or summaries.
    private func recordHistory(_ text: String, viaVoice: Bool, started: Date, outcome: RunOutcome, interrupted: Bool) {
        guard UserDefaults.standard.object(forKey: PrefKey.historyEnabled) as? Bool ?? true else { return }
        history.record(.make(task: text, result: HistoryResult(outcome, interrupted: interrupted), started: started,
                             ended: Date(), steps: taskSteps, viaVoice: viaVoice))
    }

    func saveSkill(_ skill: Skill) -> Bool {
        guard skills.save(skill) else { return false }
        skillDraft = nil
        addLog(.dim, L("Saved the skill “\(skill.name)”.", "已保存技能“\(skill.name)”。"))
        return true
    }

    func showMainWindow() {
        if let openMainWindow {
            openMainWindow()
        } else {
            NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func showHistoryWindow() {
        showMainWindow()
        showHistory = true
    }

    func showPrivacyWindow() {
        showMainWindow()
        showPrivacy = true
    }

    /// Menu bar only: no Dock icon and no app menu; the window can still be opened from the menu bar.
    static func applyMenuBarOnly(_ on: Bool) {
        NSApp.setActivationPolicy(on ? .accessory : .regular)
        if !on { NSApp.activate(ignoringOtherApps: true) }
    }

    // MARK: - Benchmark (developer menu)

    /// Runs the developer benchmark (BenchmarkRunner). It starts only here, from the app's own menu, after the
    /// person picked a task file and confirmed the full task list: no URL scheme, argument or file watcher
    /// can start it. The stop hotkey cancels the whole run.
    func runBenchmark() {
        guard !running else { return }
        guard let config = apiConfig else { return flash(.failed(L("No API key set up yet", "还没有配置 API key")), seconds: 4) }
        guard trusted else { return flash(.failed(L("No Accessibility permission yet", "还没有辅助功能权限")), seconds: 4) }
        let policy = Policy.load()
        guard let plan = BenchmarkRunner.chooseAndConfirm(policy: policy) else { return }
        running = true
        benchmarking = true
        speakingTask = false
        spokenTask = false
        pendingInterrupt = nil
        stoppedForVoice = false
        FileLog.write(.user, L("(Benchmark: \(plan.suite.tasks.count) tasks)", "（基准测试：\(plan.suite.tasks.count) 个任务）"))
        let runner = BenchmarkRunner(plan: plan, config: config, policy: policy, model: self)
        let task = Task { await runner.run() }
        Stopper.shared.track(task)
        Task {
            _ = await task.value
            Stopper.shared.untrack()
            self.running = false
            self.benchmarking = false
            self.benchProgress = nil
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

    /// The model's closing message as shown on the screen: all of it, without Markdown marks or blank lines.
    /// The window keeps the original.
    nonisolated static func reply(_ text: String, limit: Int = 400) -> String {
        let lines = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        if joined.isEmpty { return L("Done", "完成") }
        return joined.count > limit ? String(joined.prefix(limit - 1)) + "…" : joined
    }

    /// How long a reply stays on the screen: longer texts stay longer, between 5 and 45 seconds
    /// (⌃⌥Esc closes it earlier).
    /// A Chinese character takes about as long to read as half an English word.
    nonisolated static func readingTime(_ text: String) -> Double {
        let units = text.unicodeScalars.reduce(0.0) { $0 + ($1.value >= 0x2E80 ? 0.16 : 0.055) }
        return min(45, max(5, 2.5 + units))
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
        guard trusted else { return addLog(.error, L("No Accessibility permission yet.", "还没有辅助功能权限。")) }
        addLog(.dim, L("Reading the frontmost window in 3 seconds. Switch to the app you want…", "3 秒后读取最前方的窗口，请切换到目标应用…"))
        flash(.hint(L("Reading the frontmost window in 3 seconds. Switch to the app you want", "3 秒后读取最前方的窗口，请切换到目标应用")), seconds: 3)
        handOffFocus()
        Task.detached {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let start = Date()
            let snap = ScreenReader(policy: Policy.load()).snapshot()
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            await MainActor.run {
                // Shown in the window only; screen content never goes to the log file.
                self.entries.append(LogEntry(kind: .info, text: snap.text))
                self.addLog(.dim, L("Read in \(ms) ms, \(snap.text.count) characters; this text is not written to the log file", "读取用时 \(ms)ms，\(snap.text.count) 字符；这段内容不写入日志文件"))
            }
        }
    }

    // MARK: - Status bar

    private func show(_ state: HUDState) {
        hudID += 1
        hud = state
        // What the model wrote for a step stays up while the step runs; any other state clears it.
        if case .acting = state { return }
        thought = ""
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

    /// Closes a finished task's message.
    private func dismissMessage() {
        guard !running else { return }
        switch hud {
        case .done, .failed: show(.hidden)
        default: break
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
            if voice.enabled, !running { flash(.hint(L("Hold \(voice.talkKeyName) while you speak, then release", "按住\(voice.talkKeyName) 不放，说完再松开")), seconds: 2.5) }
        }
    }

    /// The microphone button: click to start, click again to send.
    func toggleListening() {
        if phase == .idle { beginListening() } else { endListening(send: true) }
    }

    /// With `confirmHold`, the microphone only turns on once the key has been held briefly, so using the key
    /// as a modifier (special characters, Option-click) never starts recording.
    private func beginListening(confirmHold: Bool = false) {
        guard voice.enabled, phase == .idle, !confirmingByVoice else { return }
        guard canRun else {
            if !confirmHold { flash(.failed(agent == nil ? L("No API key set up yet", "还没有配置 API key") : L("No Accessibility permission yet", "还没有辅助功能权限")), seconds: 3) }
            return
        }
        phase = .starting
        beginID += 1
        let id = beginID
        let asked = Date()
        Task {
            if confirmHold {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard phase == .starting, beginID == id else { return }
            }
            speaker.stop()
            // "Listening" is shown only once sound arrives, so nobody speaks into a microphone that is still off.
            show(.startingMic)
            if let problem = await SpeechInput.authorize() {
                phase = .idle
                refreshSetup()
                addLog(.error, problem)
                flash(.failed(problem == SpeechInput.noMicrophoneAccess ? L("No microphone permission", "没有麦克风权限") : L("No speech recognition permission", "没有语音识别权限")), seconds: 5)
                return
            }
            // Right after launch or a language change, it may not be known yet that the model is there.
            if SpeechInput.availability(language) != .ready, await SpeechModels.shared.refresh(language) { refreshSetup() }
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
                    onLevels: { levels in
                        guard self.phase == .listening else { return }
                        if self.hud == .startingMic {
                            self.show(.listening(""))
                            let ms = Int(Date().timeIntervalSince(asked) * 1000)
                            self.addLog(.timing, L("Microphone ready \(ms) ms after the key or button", "按下后 \(ms) 毫秒麦克风就绪"))
                        }
                        self.waveform.add(levels)
                    })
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
            addLog(.warn, L("You are speaking; stopping the current task…", "你在说话，先停下当前任务…"))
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
            if hud == .startingMic { show(.hidden) }
            return
        case .listening:
            break
        }
        phase = .finishing
        listening = false
        waveform.stop()
        guard send else {
            stoppedForVoice = false
            speech.cancel()
            phase = .idle
            flash(.hint(L("Cancelled", "已取消")), seconds: 1.2)
            return
        }
        if case .listening(let heard) = hud { show(.recognizing(heard)) } else { show(.recognizing("")) }
        Task {
            let text = await speech.finish()
            phase = .idle
            guard !text.isEmpty else {
                stoppedForVoice = false
                refreshSetup()  // in case the speech model is gone
                addLog(.dim, L("Didn't catch that. Please say it again.", "没听清，请再说一次。"))
                flash(.hint(L("Didn't catch that, please say it again", "没听清，请再说一次")), seconds: 2.5)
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

    nonisolated func showThought(_ text: String) {
        Task { @MainActor in
            // Only while the bar shows this task thinking (not the microphone, a dialog or an action).
            guard self.running, self.phase == .idle, self.hud == .thinking else { return }
            self.thought = Self.oneLine(text.split(whereSeparator: \.isNewline).last.map(String.init) ?? text, limit: 200)
        }
    }

    func addLog(_ kind: LogKind, _ text: String) {
        FileLog.write(kind, text)
        let mayUpdateBar = running && phase == .idle
        switch kind {
        case .thinking:
            if running { taskSteps += 1 }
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

    func confirm(_ what: String) async -> Bool {
        let byVoice = voice.confirmByVoice && (spokenTask || speakingTask) && phase == .idle
            && SpeechInput.availability(language) == .ready
        // Without a spoken prompt there is the dialog to read first, so allow a little longer.
        let voiceLimit: Double = speakingTask ? 5 : 8
        if speakingTask && !byVoice { speaker.say(.needConfirm) }
        show(.waiting(L("Please confirm: \(Self.oneLine(what, limit: 60))", "需要你确认：\(Self.oneLine(what, limit: 60))")))
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("DeepDive needs your confirmation", "DeepDive 需要你确认")
        alert.informativeText = L("About to do this: \(what)", "即将执行：\(what)")
            + (byVoice ? L("\n\nYou can also just say “yes” or “确认” within \(Int(voiceLimit)) seconds. Silence, an unclear answer or anything else cancels.", "\n\n也可以在 \(Int(voiceLimit)) 秒内直接说“确认”或“yes”。不说话、没听清或说别的，都会取消。") : "")
        alert.addButton(withTitle: L("Cancel", "取消"))  // default (Return) is the safe choice
        alert.addButton(withTitle: L("Go Ahead", "执行"))
        // The dialog stays the source of truth: a voice answer only presses one of its buttons.
        let dialog = AlertRunner(alert)
        let listener = byVoice ? listenForConfirmation(dialog, limit: voiceLimit) : nil
        let response = await dialog.run(onCancel: .alertFirstButtonReturn)
        listener?.cancel()
        if byVoice {
            speaker.stop()
            speech.cancel()
            confirmingByVoice = false
            waveform.stop()
        }
        let approved = response == .alertSecondButtonReturn
        addLog(approved ? .dim : .warn, approved ? L("Confirmed: \(what)", "已确认：\(what)") : L("Cancelled: \(what)", "已取消：\(what)"))
        show(.thinking)
        restore(previous)
        return approved
    }

    /// Listens for at most eight seconds (five after a spoken prompt) and then answers the open dialog:
    /// "Go Ahead" only for a clear "确认" / "yes", "Cancel" for everything else, silence included.
    /// The user can still click a button at any time; the first answer wins.
    private func listenForConfirmation(_ dialog: AlertRunner, limit: Double) -> Task<Void, Never> {
        // From the prompt on, the talk key must not start a second recording.
        confirmingByVoice = true
        return Task { @MainActor in
            if speakingTask { await speaker.sayAndWait(.confirmByVoice) }
            guard !Task.isCancelled else { return }
            var heard = ""
            var lastChange = Date()
            var ready = false
            do {
                try speech.start(
                    language: language,
                    onPartial: { text in
                        heard = text
                        lastChange = Date()
                        self.show(.waiting(L("Listening: \(Self.oneLine(text, limit: 40))", "正在听：\(Self.oneLine(text, limit: 40))")))
                    },
                    onLevels: { levels in
                        // As with a task: ask for the answer only once the microphone delivers sound.
                        if !ready {
                            ready = true
                            self.show(.waiting(L("Say “yes” to go ahead, or use the buttons in the dialog", "请说“确认”执行，或点对话框里的按钮")))
                        }
                        self.waveform.add(levels)
                    })
            } catch {
                return
            }
            let started = Date()
            // Stop at the limit, or once the answer has been quiet for a moment.
            while !Task.isCancelled, Date().timeIntervalSince(started) < limit,
                  heard.isEmpty || Date().timeIntervalSince(lastChange) < 0.8
            {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled else { return }
            let text = await speech.finish()
            waveform.stop()
            // The dialog may have been answered by a click while recognition finished.
            guard !Task.isCancelled else { return }
            let approved = VoiceSettings.isVoiceApproval(text)
            addLog(.dim, text.isEmpty ? L("Voice confirmation: no answer heard, treated as cancel", "语音确认：没听到回答，按取消处理") : L("Voice confirmation: heard “\(text)”, \(approved ? "going ahead" : "treated as cancel")", "语音确认：听到“\(text)”，\(approved ? "执行" : "按取消处理")"))
            dialog.press(approved ? .alertSecondButtonReturn : .alertFirstButtonReturn)
        }
    }

    /// Per-app consent (see Consent.swift). Always needs a click, also for spoken tasks: "始终允许" is never
    /// granted by voice. Returns nil if the task was stopped while the dialog was open.
    func askConsent(_ request: ConsentRequest) async -> ConsentAnswer? {
        if speakingTask { speaker.say(.needConfirm) }
        show(.waiting(L("Your permission is needed to operate “\(Self.oneLine(request.name, limit: 30))”", "要操作「\(Self.oneLine(request.name, limit: 30))」，需要你允许")))
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let response = await AlertRunner(ConsentPrompt.alert(for: request)).run(onCancel: .alertFirstButtonReturn)
        let answer: ConsentAnswer? = Task.isCancelled ? nil : ConsentPrompt.answer(for: response)
        switch answer {
        case .always: addLog(.dim, L("“\(request.name)” is now always allowed (you can revoke this in Privacy & Safety)", "已始终允许操作「\(request.name)」（可以在隐私与安全设置里撤销）"))
        case .temporary: addLog(.dim, L("“\(request.name)” is allowed for 8 hours", "8 小时内允许操作「\(request.name)」"))
        case .deny: addLog(.warn, L("You did not allow “\(request.name)”", "你没有允许操作「\(request.name)」"))
        case nil: break
        }
        show(.thinking)
        restore(previous)
        return answer
    }

    func ask(_ question: String) async -> String? {
        if speakingTask { speaker.say(.question) }
        show(.waiting(L("DeepDive has a question for you", "DeepDive 有个问题要问你")))
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("DeepDive has a question", "DeepDive 想问你")
        alert.informativeText = question + L("\n\n⚠️ The model wrote this question, and your answer is sent to the model provider. Do not enter passwords, verification codes or other confidential information here.", "\n\n⚠️ 这个问题是模型写的，你的回答会发给模型服务商。不要在这里输入密码、验证码或其他机密信息。")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: L("Answer", "回答"))
        alert.addButton(withTitle: L("Skip", "跳过"))
        alert.window.initialFirstResponder = field
        let answered = await AlertRunner(alert).run(onCancel: .alertSecondButtonReturn) == .alertFirstButtonReturn
        show(.thinking)
        restore(previous)
        return answered ? field.stringValue : nil
    }

    private func restore(_ app: NSRunningApplication?) {
        if let app, app.processIdentifier != getpid() {
            app.activate()
        } else {
            NSApp.deactivate()
        }
    }
}
