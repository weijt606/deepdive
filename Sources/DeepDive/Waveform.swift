import AppKit
import SwiftUI

/// The last second or so of microphone loudness, for the moving waveform. Loudness values only, never audio.
/// Separate from AppModel, so 40 updates a second redraw the waveform and not the whole window.
@MainActor
final class Waveform: ObservableObject {
    static let barCount = 30
    /// How much sound one bar stands for, in seconds.
    nonisolated static let step = 0.025

    /// Oldest first, 0...1.
    @Published private(set) var bars = [Float](repeating: 0, count: barCount)
    /// True from the first sound data until the recording ends.
    @Published private(set) var active = false
    private var pending: [Float] = []
    private var timer: Timer?

    var latest: Float { bars.last ?? 0 }

    /// The microphone delivers sound in larger pieces; the bars are played out evenly so they scroll smoothly.
    func add(_ levels: [Float]) {
        pending += levels
        active = true
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.step, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Moves on by one bar, or by more when it has fallen behind.
    func advance() {
        guard !pending.isEmpty else { return }
        let n = pending.count > 8 ? pending.count - 7 : 1
        bars = Array((bars + pending.prefix(n)).suffix(Self.barCount))
        pending.removeFirst(n)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pending = []
        active = false
        bars = [Float](repeating: 0, count: Self.barCount)
    }

    #if DEBUG
    func preview(level: Float) {
        bars = (0..<Self.barCount).map { level * abs(sin(Float($0) * 0.9) * cos(Float($0) * 0.31)) }
        active = level > 0
    }
    #endif
}

/// Bars that scroll from right (now) to left. With Reduce Motion on, five bars follow the loudness in place.
struct WaveformView: View {
    @ObservedObject var wave: Waveform
    var color: Color = .red
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            LevelMeter(level: wave.latest, color: color)
        } else {
            HStack(spacing: 2) {
                ForEach(wave.bars.indices, id: \.self) { i in
                    Capsule()
                        .fill(color.opacity(0.35 + 0.65 * Double(i) / Double(wave.bars.count - 1)))
                        .frame(width: 2.5, height: 3 + 27 * CGFloat(wave.bars[i]))
                }
            }
            .frame(height: 30)
            .accessibilityHidden(true)
        }
    }
}

/// The ring around the window's microphone button.
struct LevelRing: View {
    @ObservedObject var wave: Waveform

    var body: some View {
        let size = 34 + 16 * CGFloat(wave.latest)
        Circle()
            .stroke(Color.red.opacity(0.35), lineWidth: 4)
            .frame(width: size, height: size)
            .animation(.easeOut(duration: 0.08), value: wave.latest)
    }
}

/// The status bar's icon while a dialog waits: a hand, or the waveform while a spoken answer is recorded.
struct WaitingIcon: View {
    @ObservedObject var wave: Waveform

    var body: some View {
        if wave.active {
            WaveformView(wave: wave, color: .yellow)
        } else {
            Image(systemName: "hand.raised.fill").font(.system(size: 17)).foregroundStyle(.yellow)
        }
    }
}
