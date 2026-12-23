import AppKit
import SwiftUI

/// The small floating panel opened from the menu bar (#18): a task field, the microphone, the current
/// progress with a stop button, and the latest tasks.
///
/// It is a non-activating panel, so opening it never takes DeepDive to the front: the app the user is in
/// stays the active app, and the agent operates that one. The panel takes keyboard focus only while the user
/// types into it, and gives it back before a task starts. While it does have keyboard focus, the agent
/// refuses to send input (synthesized keys would land in the panel); see `hasKeyboardFocus`.
final class FloatingPanel: NSPanel {
    nonisolated private static let lock = NSLock()
    nonisolated(unsafe) private static var focused = false

    /// Whether the panel is the key window. Read by the agent before every action, from any thread.
    nonisolated static var hasKeyboardFocus: Bool {
        lock.lock()
        defer { lock.unlock() }
        return focused
    }

    nonisolated private static func setFocused(_ value: Bool) {
        lock.lock()
        focused = value
        lock.unlock()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func becomeKey() {
        Self.setFocused(true)
        super.becomeKey()
    }

    override func resignKey() {
        super.resignKey()
        Self.setFocused(false)
    }
}

@MainActor
final class PanelController {
    static let width: CGFloat = 360
    let panel: FloatingPanel

    init(model: AppModel) {
        panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 260),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        // Clicking a button (stop, microphone) does not take keyboard focus; only the text field does.
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingController(rootView: PanelView(model: model))
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
    }

    var isVisible: Bool { panel.isVisible }
    var frameIfVisible: NSRect? { panel.isVisible ? panel.frame : nil }

    /// Shows the panel under the menu bar, near the mouse (which is at the menu bar icon after a click there).
    /// With `typing`, it takes keyboard focus so the user can type right away; the active app stays active.
    func show(typing: Bool) {
        if !panel.isVisible { place() }
        panel.orderFrontRegardless()
        if typing { panel.makeKey() }
    }

    func hide() {
        panel.orderOut(nil)
    }

    func toggle() {
        panel.isVisible ? hide() : show(typing: true)
    }

    /// Before a task starts: hands keyboard focus back to the app the user was in, and stays on screen
    /// to show the progress.
    func releaseFocus() {
        guard panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = min(max(mouse.x - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: visible.maxY - 6))
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var history: TaskHistory
    @AppStorage(PrefKey.historyEnabled) private var historyEnabled = true
    @FocusState private var focused: Bool

    init(model: AppModel) {
        self.model = model
        history = model.history
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            inputRow
            progress
            Divider()
            recent
        }
        .padding(14)
        .padding(.top, 4)
        .frame(width: PanelController.width, alignment: .topLeading)
        .background(Button("") { model.panel?.hide() }.keyboardShortcut(.cancelAction).hidden())
    }

    private var header: some View {
        HStack(spacing: 8) {
            StatusDot(activity: model.activity)
            Text(model.statusText).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer()
            Button { model.showMainWindow() } label: { Image(systemName: "macwindow") }
                .buttonStyle(.borderless)
                .help(L("Open the DeepDive window", "打开 DeepDive 窗口"))
            Button { model.panel?.hide() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .help(L("Close the panel (Esc)", "关闭面板（Esc）"))
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            if model.voice.enabled {
                Button { model.toggleListening() } label: {
                    Image(systemName: model.listening ? "arrow.up.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(model.listening ? Color.red : Color.accentColor.opacity(model.voiceReady ? 1 : 0.4))
                }
                .buttonStyle(.plain)
                .disabled(!model.canRun)
                .help(model.listening ? L("Click to run", "点一下执行") : L("Click to start talking, click again to run", "点一下开始说话，再点一下执行"))
            }
            TextField(model.running ? L("Type a new task to interrupt the current one…", "输入新指令可以打断当前任务…") : L("What should be done? Press Return", "要做什么？回车执行"), text: $model.panelInput)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .focusEffectDisabled()
                .onSubmit { model.submitFromPanel() }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .background(Capsule().strokeBorder(Color.primary.opacity(focused ? 0.25 : 0.1)))
            if model.running && model.panelInput.isEmpty {
                Button { model.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.system(size: 26)).foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help(L("Stop (⌃⌥Esc)", "停止（⌃⌥Esc）"))
            } else {
                Button { model.submitFromPanel() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.panelInput.isEmpty || !model.canRun ? Color.secondary.opacity(0.5) : Color.accentColor)
                .disabled(model.panelInput.isEmpty || !model.canRun)
                .help(L("Run (Return)", "执行（回车）"))
            }
        }
    }

    @ViewBuilder private var progress: some View {
        switch model.hud {
        case .done(let text):
            line(Image(systemName: "checkmark.circle.fill").foregroundStyle(.green), text)
        case .failed(let text):
            line(Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange), text)
        case .waiting(let text):
            line(Image(systemName: "hand.raised.fill").foregroundStyle(.yellow), text)
        case .acting(let text) where model.running:
            line(ProgressView().controlSize(.small), text)
        case _ where model.running:
            line(ProgressView().controlSize(.small), L("Thinking…", "思考中…"))
        default:
            Text(L("DeepDive operates the app you are using without taking its focus. ⌃⌥Esc stops it at any time.", "DeepDive 会操作你正在用的应用，不会抢走它的焦点。⌃⌥Esc 随时停止。"))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ icon: some View, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            icon.frame(width: 16)
            Text(text).font(.system(size: 12)).lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Recent tasks", "最近的任务")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Button(L("Full History…", "全部历史…")) { model.showHistoryWindow() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            if !historyEnabled {
                Text(L("Task history is off (turn it on in Privacy & Safety)", "任务历史已关闭（隐私与安全设置里可以打开）")).font(.system(size: 11)).foregroundStyle(.tertiary)
            } else if history.entries.isEmpty {
                Text(L("No tasks yet", "还没有任务记录")).font(.system(size: 11)).foregroundStyle(.tertiary)
            } else {
                ForEach(history.entries.prefix(4)) { entry in
                    HistoryRow(entry: entry, compact: true)
                }
            }
        }
    }
}

extension AppModel {
    /// One line for the panel and the menu bar menu.
    var statusText: String {
        switch activity {
        case .setupNeeded: L("Setup needed", "需要完成设置")
        case .listening: L("Listening…", "正在听…")
        case .working: L("Working…", "执行中…")
        case .ready: voice.talkKey == .off ? L("Ready", "就绪") : L("Ready: hold \(voice.talkKeyName) to talk", "就绪：按住\(voice.talkKeyName) 说话")
        }
    }
}
