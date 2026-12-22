import AVFoundation
import Testing

@testable import deepdive

@Suite("Waveform")
@MainActor
struct WaveformTests {
    @Test func barsScrollInOrder() {
        let wave = Waveform()
        wave.add([0.1, 0.2])
        #expect(wave.active)
        wave.advance()
        #expect(wave.latest == 0.1)
        wave.advance()
        #expect(Array(wave.bars.suffix(2)) == [0.1, 0.2])
        wave.advance()  // nothing new: the picture stays
        #expect(wave.latest == 0.2)
        #expect(wave.bars.count == Waveform.barCount)
        wave.stop()
        #expect(!wave.active && wave.bars.allSatisfy { $0 == 0 })
    }

    @Test func catchesUpWhenBehind() {
        let wave = Waveform()
        wave.add((1...40).map { Float($0) / 40 })
        wave.advance()
        #expect(wave.latest == Float(33) / 40)
        wave.stop()
    }

    private func buffer(_ samples: [Float]) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, s) in samples.enumerated() { buffer.floatChannelData?[0][i] = s }
        return buffer
    }

    @Test func aBufferBecomesOneLevelPerStep() throws {
        // 0.1 s: silence, then loud.
        let b = try buffer([Float](repeating: 0, count: 2400) + [Float](repeating: 0.5, count: 2400))
        #expect(SpeechInput.levels(of: b) == [0, 0, 1, 1])
        #expect(!SpeechInput.isDigitalSilence(b))
        #expect(try SpeechInput.levels(of: buffer([0.5])).count == 1)
        #expect(try SpeechInput.isDigitalSilence(buffer([0, 0, 0])))
    }
}
