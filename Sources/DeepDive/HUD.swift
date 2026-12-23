import AppKit
import Combine
import SwiftUI

/// What the floating status bar shows. It is visible in every app, so the user always knows what DeepDive is doing.
enum HUDState: Equatable {
    case hidden
    /// A short tip, such as how to use the talk key.
    case hint(String)
    /// The microphone is turning on; nothing is recorded yet.
    case startingMic
    case listening(String)
    case recognizing(String)
    case thinking
    case acting(String)
    case waiting(String)
    case done(String)
    case failed(String)
}

/// A click-through panel at the top centre of the screen: DeepDive answers here, in text. It never takes focus
/// or mouse clicks, and it is not part of any screenshot DeepDive sends (screenshots capture only the target window).
@MainActor
final class HUDController {
    private let panel: NSPanel
    private weak var model: AppModel?
    private var cancellable: AnyCancellable?
    nonisolated static let size = NSSize(width: 620, height: 240)

    init(model: AppModel) {
        self.model = model
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityElement(false)
        let host = NSHostingView(rootView: HUDView(model: model))
        host.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = host

        cancellable = model.$hud
            .map { $0 != .hidden }
            .removeDuplicates()
            .sink { [weak self] visible in
                MainActor.assumeIsolated { visible ? self?.show() : self?.hide() }
            }
    }

    private func show() {
        // The screen with the mouse is where the user is looking.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(Self.origin(in: frame, below: model?.panel?.frameIfVisible))
        }
        panel.orderFrontRegardless()
    }

    /// Top centre of the screen, or just below the quick panel if that is in the way.
    nonisolated static func origin(in screen: NSRect, below quickPanel: NSRect?) -> NSPoint {
        var frame = NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height)
        if let quickPanel, quickPanel.intersects(frame) {
            let y = quickPanel.minY - size.height
            if y >= screen.minY { frame.origin.y = y }
        }
        return frame.origin
    }

    private func hide() {
        // Let the fade-out animation finish first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.model?.hud == .hidden else { return }
                self.panel.orderOut(nil)
            }
        }
    }
}

struct HUDView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack {
            if model.hud != .hidden {
                bar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .frame(width: HUDController.size.width, height: HUDController.size.height, alignment: .top)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.hud)
        .animation(.easeOut(duration: 0.15), value: model.thought)
    }

    private var bar: some View {
        FittedWidth(range: 280...560) {
            HStack(spacing: 12) {
                icon.frame(minWidth: 30, minHeight: 30, maxHeight: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(isReply ? 10 : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        // A live transcript keeps its newest words visible; messages keep their beginning.
                        .truncationMode(isTranscript ? .head : .tail)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(white: 0.11).opacity(0.94))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(accent.opacity(0.55), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6))
        .padding(.top, 10)
    }

    @ViewBuilder private var icon: some View {
        switch model.hud {
        case .listening: WaveformView(wave: model.waveform)
        case .startingMic, .recognizing, .thinking: ProgressView().controlSize(.small).tint(.white)
        case .acting: Image(systemName: "cursorarrow.motionlines").font(.system(size: 17)).foregroundStyle(.cyan)
        case .waiting: WaitingIcon(wave: model.waveform)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 17)).foregroundStyle(.orange)
        case .hint: Image(systemName: "keyboard").font(.system(size: 16)).foregroundStyle(.white.opacity(0.8))
        case .hidden: EmptyView()
        }
    }

    private var title: String {
        switch model.hud {
        case .startingMic: L("Turning on the microphone…", "正在打开麦克风…")
        case .listening(let text): text.isEmpty ? L("Listening…", "正在听…") : text
        case .recognizing(let text): text.isEmpty ? L("Recognizing…", "识别中…") : text
        case .thinking: model.thought.isEmpty ? L("Thinking…", "思考中…") : model.thought
        // The model's own sentence, if it wrote one, says more than the step; the step is then the second line.
        case .acting(let step): model.thought.isEmpty ? step : model.thought
        case .waiting(let text), .done(let text), .failed(let text), .hint(let text): text
        case .hidden: ""
        }
    }

    /// Text that grows at its end (a live transcript, the model's reply as it arrives).
    private var isTranscript: Bool {
        switch model.hud {
        case .listening, .recognizing: true
        case .thinking, .acting: !model.thought.isEmpty
        default: false
        }
    }

    /// The model's closing message: shown in full.
    private var isReply: Bool {
        if case .done = model.hud { return true }
        return false
    }

    private var subtitle: String? {
        let talk = model.voice.talkKey == .off ? nil : model.voice.talkKeyName
        switch model.hud {
        case .listening: return talk.map { L("Release \($0) to run · click or press any other key to cancel", "松开\($0) 执行 · 点鼠标或按其他键取消") } ?? L("Click 🎙 again to run", "再点一次 🎙 执行")
        case .startingMic: return L("Speak when the waveform appears", "看到波形再开始说")
        case .recognizing: return L("Recognizing…", "识别中…")
        case .acting(let step) where !model.thought.isEmpty: return step
        case .thinking, .acting: return L("⌃⌥Esc to stop", "⌃⌥Esc 停止") + (talk.map { L(" · hold \($0) to interrupt", " · 按住\($0) 插话") } ?? "")
        case .waiting: return L("Please choose in the DeepDive dialog", "请在 DeepDive 的对话框里选择")
        case .done(let reply) where AppModel.readingTime(reply) > 12:
            return L("⌃⌥Esc to close · full text in the DeepDive window", "⌃⌥Esc 关闭 · 全文在 DeepDive 窗口")
        case .failed: return L("Details are in the DeepDive window", "详情见 DeepDive 窗口")
        default: return nil
        }
    }

    private var accent: Color {
        switch model.hud {
        case .listening: .red
        case .startingMic, .acting, .thinking, .recognizing: .cyan
        case .waiting: .yellow
        case .done: .green
        case .failed: .orange
        default: .white
        }
    }
}

/// As wide as its content wants within a range, and then as tall as the wrapped text needs at that width.
struct FittedWidth: Layout {
    var range: ClosedRange<CGFloat>

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = min(range.upperBound, max(range.lowerBound, content.sizeThatFits(.unspecified).width.rounded(.up)))
        return CGSize(width: width, height: content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Five bars that follow the microphone level.
struct LevelMeter: View {
    var level: Float
    var color: Color = .red
    private let weights: [CGFloat] = [0.45, 0.75, 1, 0.75, 0.45]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: 3.5, height: 5 + 20 * CGFloat(level) * weights[i])
            }
        }
        .animation(.easeOut(duration: 0.08), value: level)
    }
}
