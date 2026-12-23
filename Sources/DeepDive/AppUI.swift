import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Header(model: model)
            Divider()
            if let progress = model.benchProgress {
                BenchBanner(text: progress)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.setup.contains(where: { !$0.ok }) {
                            SetupCard(model: model)
                        }
                        if model.entries.isEmpty {
                            EmptyState(model: model)
                        } else {
                            ForEach(model.entries) { entry in
                                EntryRow(entry: entry).id(entry.id)
                            }
                        }
                        if model.running {
                            WorkingRow(hud: model.hud).id("working")
                        } else if model.skillDraft != nil {
                            Button { model.showSaveSkill = true } label: {
                                Label(L("Save as Skill…", "存为技能…"), systemImage: "square.and.arrow.down")
                            }
                            .controlSize(.small)
                            .help(L("Keep the steps of this task to use again", "保留这次任务的步骤，以后可以再用"))
                        }
                    }
                    .padding(14)
                }
                .onChange(of: model.entries.count) {
                    withAnimation(.easeOut(duration: 0.2)) {
                        if model.running { proxy.scrollTo("working", anchor: .bottom) }
                        else if let last = model.entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
            Divider()
            Composer(model: model)
        }
        .frame(minWidth: 480, minHeight: 440)
        .sheet(isPresented: $model.showSettings) {
            SettingsView(model: model)
        }
        .background(EmptyView().sheet(isPresented: $model.showHistory) { HistoryListView(history: model.history) })
        .background(EmptyView().sheet(isPresented: $model.showPrivacy) { PrivacySettingsView(model: model) })
        .background(EmptyView().sheet(isPresented: $model.showSkills) { SkillsView(model: model) })
        .background(EmptyView().sheet(isPresented: $model.showSaveSkill) {
            if let draft = model.skillDraft { SaveSkillView(model: model, draft: draft) }
        })
        .onAppear { model.openMainWindow = { openWindow(id: "main") } }
    }
}

/// Shown while the developer benchmark runs.
private struct BenchBanner: View {
    var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
            Text(text).lineLimit(1)
            Spacer()
            Text(L("⌃⌥Esc to stop", "⌃⌥Esc 停止")).foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12))
    }
}

// MARK: - Header

private struct Header: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(activity: model.activity)
            VStack(alignment: .leading, spacing: 1) {
                Text(statusText).font(.system(size: 13, weight: .semibold))
                Button { model.showSettings = true } label: {
                    Text(model.modelName).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .buttonStyle(.plain)
                .help(L("Model and API settings", "模型与 API 设置"))
            }
            Spacer()
            if model.voice.enabled {
                Menu {
                    Picker(L("Speech language", "识别语言"), selection: $model.language) {
                        ForEach(VoiceSettings.languageChoices(including: model.language), id: \.id) { choice in
                            Text(choice.name).tag(choice.id)
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button(L("Use Default (config file or system language)", "恢复默认（配置文件或系统语言）")) { model.resetLanguage() }
                } label: {
                    Label(VoiceSettings.languageName(model.language), systemImage: "globe")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L("Speech recognition language", "语音识别的语言"))
            }
            Menu {
                Button(L("Model and API Settings…", "模型与 API 设置…")) { model.showSettings = true }
                Button(L("Privacy & Safety…", "隐私与安全…")) { model.showPrivacy = true }
                Button(L("Task History…", "任务历史…")) { model.showHistory = true }
                Button(L("Skills…", "技能…")) { model.showSkills = true }
                Button(L("Show Quick Panel", "显示快捷面板")) { model.panel?.show(typing: true) }
                if model.voice.speak != .off {
                    Menu(L("Reply Voice", "播报声音")) {
                        Picker(L("Reply Voice", "播报声音"), selection: Binding(get: { model.replyVoice }, set: { model.replyVoice = $0 })) {
                            Text(L("Automatic (calm male voice)", "自动（沉稳男声）")).tag("")
                            ForEach(ReplyVoice.installed(chinese: model.repliesInChinese)) { Text($0.title).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        Divider()
                        Button(L("Play a Sample", "试听")) { model.testReplyVoice() }
                        Button(L("Download More Voices…", "下载更多声音…")) { ReplyVoice.openDownloads() }
                    }
                }
                Divider()
                Button(L("Read Current Window (Debug)", "读取当前窗口（调试）")) { model.dumpScreen() }.disabled(model.running || !model.trusted)
                Button(L("Clear Conversation", "清空对话")) { model.clearConversation() }.disabled(model.running || model.entries.isEmpty)
                Divider()
                Button(L("Open Log Folder", "打开日志文件夹")) { NSWorkspace.shared.activateFileViewerSelecting([FileLog.url]) }
                Button(L("Open Config Folder", "打开配置文件夹")) { NSWorkspace.shared.open(Config.file.deletingLastPathComponent()) }
                Divider()
                Text("DeepDive \(DeepDive.version)")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusText: String {
        switch model.activity {
        case .setupNeeded: L("Setup needed", "需要完成设置")
        case .listening: L("Listening…", "正在听…")
        case .working: L("Working", "执行中")
        case .ready: model.voice.talkKey == .off ? L("Ready", "就绪") : L("Ready · hold \(model.voice.talkKeyName) to talk", "就绪 · 按住\(model.voice.talkKeyName) 说话")
        }
    }
}

struct StatusDot: View {
    var activity: Activity
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(color.opacity(0.5), lineWidth: 6).scaleEffect(pulse ? 1.6 : 1).opacity(pulse ? 0 : 0.8))
            .onAppear { pulse = true }
            .animation(animated ? .easeOut(duration: 1.1).repeatForever(autoreverses: false) : .default, value: pulse)
    }

    private var animated: Bool { activity == .listening || activity == .working }

    private var color: Color {
        switch activity {
        case .setupNeeded: .orange
        case .ready: .green
        case .listening: .red
        case .working: .blue
        }
    }
}

// MARK: - Setup checklist

private struct SetupCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                let done = model.setup.filter(\.ok).count
                Text(L("\(done)/\(model.setup.count) done", "已完成 \(done)/\(model.setup.count)")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(model.setup.filter { !$0.ok }) { item in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.ok ? "checkmark.circle.fill" : (item.required ? "exclamationmark.circle.fill" : "circle.dashed"))
                        .foregroundStyle(item.ok ? .green : (item.required ? .orange : .secondary))
                        .font(.system(size: 15))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.system(size: 12, weight: .medium))
                        Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if let action = item.action {
                        Button(action) { model.fix(item.kind) }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .tint(item.required ? .orange : .accentColor)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(model.activity == .setupNeeded ? 0.1 : 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.25)))
    }

    private var title: String {
        model.activity == .setupNeeded ? L("A few steps before you start", "开始之前，还差几步") : L("A few steps for voice and screenshots (optional)", "语音和截图还差几步（可选）")
    }
}

// MARK: - Empty state

private struct EmptyState: View {
    @ObservedObject var model: AppModel
    private let examples = [
        L("Open Notes and create a note that says: buy milk tomorrow", "打开备忘录，新建一条笔记，写上：明天买牛奶"),
        L("Search for DeepSeek in Safari", "在 Safari 里搜索 DeepSeek"),
        L("Open Calendar and check what is planned for tomorrow", "打开日历，看看明天有什么安排"),
    ]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: model.voice.enabled ? "waveform.circle.fill" : "text.bubble.fill")
                .font(.system(size: 54))
                .foregroundStyle(.tint)
                .padding(.top, 18)
            VStack(spacing: 6) {
                Text(L("Say it, and your Mac does it", "说一句，Mac 帮你做完")).font(.system(size: 18, weight: .semibold))
                Text(howTo).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if model.voice.talkKey != .off {
                HStack(spacing: 6) {
                    KeyCap(model.voice.talkKey == .rightCommand ? L("Right ⌘", "右 ⌘") : L("Right ⌥", "右 ⌥"))
                    Text(L("Hold to talk, release to run", "按住说话，松开执行")).font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("·").foregroundStyle(.tertiary)
                    KeyCap("⌃⌥Esc")
                    Text(L("Stop", "停止")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 6) {
                Text(L("Try these", "试试这些")).font(.system(size: 11)).foregroundStyle(.tertiary)
                ForEach(examples, id: \.self) { example in
                    Button { model.input = example } label: {
                        Text(example).font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .background(Capsule().fill(Color.accentColor.opacity(0.1)))
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 10)
    }

    private var howTo: String {
        if model.voice.talkKey != .off {
            return L("Hold \(model.voice.talkKeyName) in any app and say your task, or type it below.\nDeepDive reads the frontmost window, then clicks and types for you.", "在任何应用里按住\(model.voice.talkKeyName) 说出任务，或者在下面输入。\nDeepDive 会读取最前方的窗口，替你点击和输入。")
        }
        return L("Type a task below. DeepDive reads the frontmost window, then clicks and types for you.", "在下面输入任务。DeepDive 会读取最前方的窗口，替你点击和输入。")
    }
}

struct KeyCap: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.2)))
    }
}

// MARK: - Conversation

private struct EntryRow: View {
    let entry: LogEntry

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if entry.viaVoice { Image(systemName: "mic.fill").font(.system(size: 10)) }
                    Text(entry.text).textSelection(.enabled)
                }
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor))
            }
            .padding(.top, 6)
        case .action:
            line(icon: "arrow.turn.down.right", color: .blue, text: entry.text)
        case .success:
            card(icon: "checkmark.circle.fill", color: .green, text: entry.text)
        case .error:
            card(icon: "xmark.octagon.fill", color: .red, text: entry.text)
        case .warn:
            if entry.text.hasPrefix("🔒") {
                line(icon: "lock.fill", color: .orange, text: entry.text.dropFirst().trimmingCharacters(in: .whitespaces))
            } else {
                line(icon: "exclamationmark.triangle", color: .orange, text: entry.text)
            }
        case .info:
            Text(entry.text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        case .dim, .thinking, .timing:
            Text(entry.text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.leading, 22)
        }
    }

    private func line(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 11, weight: .semibold)).frame(width: 14)
            Text(text).font(.system(size: 12)).textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func card(icon: String, color: Color, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).font(.system(size: 14))
            Text(text).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(color.opacity(0.2)))
    }
}

private struct WorkingRow: View {
    let hud: HUDState

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer()
            KeyCap("⌃⌥Esc")
            Text(L("Stop", "停止")).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.leading, 2)
    }

    private var text: String {
        switch hud {
        case .acting(let s): s
        case .waiting(let s): s
        default: L("Thinking…", "思考中…")
        }
    }
}

// MARK: - Composer

private struct Composer: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            if model.voice.enabled {
                MicButton(model: model)
            }
            TextField(placeholder, text: $model.input)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .focusEffectDisabled()
                .onSubmit { model.submit() }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .background(Capsule().strokeBorder(Color.primary.opacity(focused ? 0.25 : 0.1)))
            if model.running && model.input.isEmpty {
                Button { model.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 28)).foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help(L("Stop (⌃⌥Esc)", "停止（⌃⌥Esc）"))
            } else {
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.input.isEmpty || !model.canRun ? Color.secondary.opacity(0.5) : Color.accentColor)
                .disabled(model.input.isEmpty || !model.canRun)
                .help(model.running ? L("Interrupt the current task and do this instead", "打断当前任务，改做这条") : L("Run (Return)", "执行（回车）"))
            }
        }
        .padding(12)
        .onAppear { focused = true }
    }

    private var placeholder: String {
        if model.running { return L("Type a new task to interrupt the current one…", "输入新指令可以打断当前任务…") }
        return L("Tell DeepDive what to do, then press Return", "告诉 DeepDive 要做什么，回车执行")
    }
}

private struct MicButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button { model.toggleListening() } label: {
            ZStack {
                Circle()
                    .fill(model.listening ? Color.red : Color.accentColor.opacity(model.voiceReady ? 1 : 0.35))
                    .frame(width: 34, height: 34)
                if model.listening {
                    LevelRing(wave: model.waveform)
                }
                Image(systemName: model.listening ? "arrow.up" : "mic.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .disabled(!model.canRun)
        .help(help)
    }

    private var help: String {
        if model.listening { return L("Click to run", "点一下执行") }
        let key = model.voice.talkKey == .off ? "" : L("; or hold \(model.voice.talkKeyName) in any app to talk", "；也可以在任何应用里按住\(model.voice.talkKeyName) 说话")
        return L("Click to start talking, click again to run", "点一下开始说话，再点一下执行") + key
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.statusText)
        Divider()
        Button(L("Quick Panel", "快捷面板")) {
            // After the menu has closed, so the panel keeps keyboard focus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { model.panel?.show(typing: true) }
        }
        .keyboardShortcut("k")
        if model.voice.enabled {
            Button(model.listening ? L("Run What I Said", "执行刚才说的") : L("Start Talking", "开始说话")) { model.toggleListening() }
                .disabled(!model.canRun)
        }
        Button(L("Stop Task", "停止任务")) { model.stop() }
            .disabled(!model.running)
        Divider()
        Button(L("Open DeepDive Window", "打开 DeepDive 窗口")) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(L("Model and API Settings…", "模型与 API 设置…")) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            model.showSettings = true
        }
        Button(L("Privacy & Safety…", "隐私与安全…")) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            model.showPrivacy = true
        }
        Button(L("Task History…", "任务历史…")) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            model.showHistory = true
        }
        Button(L("Skills…", "技能…")) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            model.showSkills = true
        }
        Button(L("Quit DeepDive", "退出 DeepDive")) { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

extension Activity {
    var menuBarSymbol: String {
        switch self {
        case .setupNeeded: "exclamationmark.circle"
        case .ready: "waveform"
        case .listening: "mic.fill"
        case .working: "bolt.fill"
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Closing the window keeps DeepDive in the menu bar, so the talk key keeps working.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if UserDefaults.standard.bool(forKey: PrefKey.menuBarOnly) { NSApp.setActivationPolicy(.accessory) }
    }
}

struct DeepDiveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("DeepDive", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 540, height: 620)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(L("Model and API Settings…", "模型与 API 设置…")) { model.showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appSettings) {
                // Developers only: runs the task file you pick, after listing every task for confirmation.
                Button(L("Run Benchmark (Developer)…", "运行基准测试（开发者）…")) { model.runBenchmark() }
                    .disabled(model.running || !model.canRun)
            }
        }

        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(model: model)
        }
    }
}

/// The menu bar icon. It exists for the app's whole life, so it is where the panel gets a way to reopen
/// the main window after it was closed.
private struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.activity.menuBarSymbol)
            .onAppear { model.openMainWindow = { openWindow(id: "main") } }
    }
}
