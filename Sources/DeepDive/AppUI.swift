import AppKit
import ApplicationServices
import SwiftUI

struct LogEntry: Identifiable {
    let id = UUID()
    let kind: LogKind
    let text: String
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

@MainActor
final class AppModel: ObservableObject, AgentHost {
    @Published var entries: [LogEntry] = []
    @Published var input = ""
    @Published var running = false
    @Published var trusted = AXIsProcessTrusted()
    @Published var statusLine = ""

    private var agent: Agent?
    private var current: Task<Void, Never>?
    private var hotkeyInstalled = false
    private var trustTimer: Timer?
    /// The app the user was in before switching to DeepDive; tasks run against it.
    private var lastOtherApp: NSRunningApplication?

    init() {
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
        let policy = Policy.load()
        if let config = LLMConfig.load() {
            agent = Agent(client: LLMClient(config: config), policy: policy, host: nil)
            statusLine = "v\(DeepDive.version) · \(config.model) · 截图\(config.vision ? "开" : "关")"
        } else {
            statusLine = "未配置 API key"
        }
        Stopper.shared.onStop = { [weak self] in
            Task { @MainActor in self?.addLog(.warn, "⏹ 收到停止指令，正在停止…") }
        }
    }

    func onAppear() {
        agent?.host = self
        if agent == nil {
            addLog(.error, "没有找到 API key，请在 \(Config.file.path) 里填写 DEEPDIVE_API_KEY，然后重新打开 DeepDive。")
        }
        checkTrust(prompt: true)
        if !trusted {
            trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.checkTrust(prompt: false) }
            }
        }
    }

    func checkTrust(prompt: Bool) {
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        trusted = AXIsProcessTrustedWithOptions(options)
        guard trusted else { return }
        trustTimer?.invalidate()
        trustTimer = nil
        if !hotkeyInstalled {
            hotkeyInstalled = Stopper.shared.installHotkey()
            addLog(.dim, hotkeyInstalled ? "已获得辅助功能权限。随时按 ⌃⌥Esc 停止。" : "已获得权限，但停止快捷键没装上，请用窗口里的“停止”按钮。")
        }
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func submit() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running, let agent else { return }
        input = ""
        if text == "/reset" {
            agent.reset()
            addLog(.dim, "上下文已清空。")
            return
        }
        guard trusted else {
            addLog(.error, "还没有辅助功能权限。")
            return
        }
        addLog(.user, "› " + text)
        running = true
        handOffFocus()
        let task = Task.detached { [agent] in
            await Self.waitUntilNotFrontmost()
            await agent.run(task: text)
        }
        current = task
        Stopper.shared.track(task)
        Task {
            await task.value
            self.running = false
            self.current = nil
            Stopper.shared.track(nil)
        }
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

    func stop() {
        Stopper.shared.stop()
    }

    /// Debug: shows what the model would see for the frontmost window (with the blocklist applied).
    func dumpScreen() {
        guard trusted else { return addLog(.error, "还没有辅助功能权限。") }
        addLog(.dim, "3 秒后读取最前方窗口，请切换到目标应用…")
        handOffFocus()
        Task.detached {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let start = Date()
            let snap = ScreenReader(policy: Policy.load()).snapshot()
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            await MainActor.run {
                self.entries.append(LogEntry(kind: .info, text: snap.text))
                self.addLog(.dim, "（读取用时 \(ms)ms，\(snap.text.count) 字符；这段内容不写入日志文件）")
            }
        }
    }

    // MARK: - AgentHost

    nonisolated func log(_ kind: LogKind, _ text: String) {
        Task { @MainActor in self.addLog(kind, text) }
    }

    func addLog(_ kind: LogKind, _ text: String) {
        entries.append(LogEntry(kind: kind, text: text))
        if entries.count > 500 { entries.removeFirst(entries.count - 500) }
        FileLog.write(kind, text)
    }

    nonisolated func confirm(_ what: String) async -> Bool {
        await MainActor.run {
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
            restore(previous)
            return approved
        }
    }

    nonisolated func ask(_ question: String) async -> String? {
        await MainActor.run {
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

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            if !model.trusted {
                HStack {
                    Text("需要“辅助功能”权限：在设置里给 DeepDive 打勾。")
                    Spacer()
                    Button("打开设置") { model.openAccessibilitySettings() }
                }
                .padding(10)
                .background(Color.yellow.opacity(0.25))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(model.entries) { entry in
                            Text(entry.text)
                                .font(.system(size: 12, design: entry.kind == .info ? .monospaced : .default))
                                .foregroundStyle(color(entry.kind))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(entry.id)
                        }
                    }
                    .padding(10)
                }
                .onChange(of: model.entries.count) {
                    if let last = model.entries.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }

            Divider()
            HStack(spacing: 8) {
                TextField(model.running ? "正在执行…" : "告诉 DeepDive 要做什么，回车执行", text: $model.input)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.running)
                    .onSubmit { model.submit() }
                if model.running {
                    Button("停止") { model.stop() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("执行") { model.submit() }.disabled(model.input.isEmpty || !model.trusted)
                }
            }
            .padding(10)
            HStack {
                Text(model.statusLine)
                Spacer()
                Button("读取当前窗口") { model.dumpScreen() }.buttonStyle(.link).disabled(model.running)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding([.horizontal, .bottom], 10)
        }
        .onAppear { model.onAppear() }
    }

    private func color(_ kind: LogKind) -> Color {
        switch kind {
        case .user: .primary
        case .info: .primary
        case .dim: .secondary
        case .action: .blue
        case .warn: .orange
        case .error: .red
        case .success: .green
        }
    }
}

struct DeepDiveApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("DeepDive", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 460, minHeight: 360)
        }
        .defaultSize(width: 520, height: 520)
    }
}
