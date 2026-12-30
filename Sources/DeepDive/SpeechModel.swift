import AVFoundation
import Speech

/// On-device speech models that DeepDive can download itself (macOS 26 and later), for languages the Mac has no
/// Dictation model for. The model comes from Apple; recognition runs on this Mac.
@MainActor
final class SpeechModels {
    enum State: Equatable, Sendable {
        /// Needs a newer macOS, or there is no model for the language.
        case unavailable
        case downloadable
        /// 0...1
        case downloading(Double)
        case installed
    }

    static let shared = SpeechModels()

    private var states: [String: State] = [:]
    private var downloads: Set<String> = []

    /// What is known so far; `refresh` looks again.
    func state(_ language: String) -> State { states[language] ?? .unavailable }

    /// Returns true if the state changed.
    func refresh(_ language: String) async -> Bool {
        let new = await Self.currentState(language)
        // While DeepDive downloads the model itself, the progress comes from there.
        guard !downloads.contains(language), new != states[language] else { return false }
        states[language] = new
        return true
    }

    /// Downloads and installs the model. `onChange` is called while it goes on.
    func download(_ language: String, onChange: @escaping @MainActor () -> Void) async throws {
        guard downloads.insert(language).inserted else { return }
        states[language] = .downloading(0)
        onChange()
        defer { downloads.remove(language) }
        do {
            try await Self.install(language) { fraction in
                guard self.downloads.contains(language) else { return }
                self.states[language] = .downloading(fraction)
                onChange()
            }
        } catch {
            states[language] = await Self.currentState(language)
            throw error
        }
        states[language] = await Self.currentState(language)
    }

    nonisolated static func currentState(_ language: String) async -> State {
        #if compiler(>=6.2)
        if #available(macOS 26, *), let module = await SpeechModule26.find(language) {
            switch await AssetInventory.status(forModules: [module.module]) {
            case .installed: return .installed
            // A download that DeepDive did not start, or that was cut off: offer it, which also continues it.
            case .supported, .downloading: return .downloadable
            default: return .unavailable
            }
        }
        #endif
        return .unavailable
    }

    private nonisolated static func install(_ language: String, progress: @escaping @MainActor (Double) -> Void) async throws {
        #if compiler(>=6.2)
        if #available(macOS 26, *), let module = await SpeechModule26.find(language) {
            // An app may hold models for a few languages only; let go of one when that is used up.
            let reserved = await AssetInventory.reservedLocales
            var released: Locale?
            if reserved.count >= AssetInventory.maximumReservedLocales, !reserved.contains(module.locale), let other = reserved.first {
                await AssetInventory.release(reservedLocale: other)
                released = other
            }
            do {
                try await fetch(module, progress: progress)
            } catch {
                if let released {
                    await AssetInventory.release(reservedLocale: module.locale)
                    _ = try? await AssetInventory.reserve(locale: released)
                }
                throw error
            }
        }
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private nonisolated static func fetch(_ module: SpeechModule26, progress: @escaping @MainActor (Double) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module.module]) else { return }
        let watcher = Task {
            while !Task.isCancelled {
                await progress(request.progress.fractionCompleted)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        defer { watcher.cancel() }
        try await request.downloadAndInstall()
    }
    #endif
}

/// A running recognition that takes sound and reports text.
protocol SpeechSession: AnyObject {
    /// Called on the audio thread.
    func append(_ buffer: AVAudioPCMBuffer)
    /// No more sound: report the rest of the text, then that it is done.
    func end()
    func cancel()
}

#if compiler(>=6.2)
/// The recognizer for a language: the general one, or the Dictation one on Macs that can't run it.
@available(macOS 26, *)
enum SpeechModule26 {
    case speech(SpeechTranscriber, Locale)
    case dictation(DictationTranscriber, Locale)

    static func find(_ language: String) async -> SpeechModule26? {
        let wanted = Locale(identifier: language)
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            return .speech(SpeechTranscriber(locale: locale, preset: .progressiveTranscription), locale)
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            return .dictation(DictationTranscriber(locale: locale, preset: .progressiveLongDictation), locale)
        }
        return nil
    }

    var module: any SpeechModule {
        switch self {
        case .speech(let m, _): m
        case .dictation(let m, _): m
        }
    }

    var locale: Locale {
        switch self {
        case .speech(_, let l), .dictation(_, let l): l
        }
    }

    /// Calls `onText` with everything heard so far, until the recognition ends.
    func read(_ onText: (String) async -> Void) async throws {
        var text = RunningTranscript()
        switch self {
        case .speech(let m, _):
            for try await r in m.results { await onText(text.add(String(r.text.characters), final: r.isFinal)) }
        case .dictation(let m, _):
            for try await r in m.results { await onText(text.add(String(r.text.characters), final: r.isFinal)) }
        }
    }
}

@available(macOS 26, *)
final class AnalyzerSession: SpeechSession {
    private struct Sound: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    /// Sound waits here while the model is still loading, so no words are lost.
    private let sound: AsyncStream<Sound>.Continuation
    private var task: Task<Void, Never>?

    /// `onUpdate` receives the text so far (nil if there is nothing new) and whether the recognition is over.
    init(language: String, onUpdate: @escaping @MainActor (String?, Bool) -> Void) {
        let (stream, sound) = AsyncStream<Sound>.makeStream()
        self.sound = sound
        task = Task.detached(priority: .userInitiated) {
            do {
                try await Self.recognize(stream, language: language, stop: { sound.finish() }) { await onUpdate($0, false) }
            } catch where !Task.isCancelled {
                FileLog.write(.error, L("Speech recognition failed: \(error.localizedDescription)", "语音识别失败：\(error.localizedDescription)"))
            } catch {}
            await onUpdate(nil, true)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { sound.yield(Sound(buffer: buffer)) }
    func end() { sound.finish() }
    func cancel() {
        sound.finish()
        task?.cancel()
    }

    private static func recognize(_ sounds: AsyncStream<Sound>, language: String, stop: @escaping @Sendable () -> Void,
                                  onText: @escaping @Sendable (String) async -> Void) async throws {
        guard let module = await SpeechModule26.find(language),
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module.module])
        else { throw SpeechInput.Failure.noOnDeviceModel(language) }
        let analyzer = SpeechAnalyzer(modules: [module.module], options: .init(priority: .userInitiated, modelRetention: .lingering))
        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let reader = Task {
            // If recognition breaks off, stop taking sound, so the microphone is turned off right away.
            defer { stop() }
            try await module.read(onText)
        }
        do {
            try await analyzer.start(inputSequence: inputs)
            var converter: AVAudioConverter?
            for await sound in sounds {
                if converter == nil {
                    converter = AVAudioConverter(from: sound.buffer.format, to: format)
                    converter?.primeMethod = .none
                }
                if let converter, let buffer = convert(sound.buffer, with: converter) { feed.yield(AnalyzerInput(buffer: buffer)) }
            }
            feed.finish()
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await reader.value
        } catch {
            feed.finish()
            reader.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }
        var given = false
        let status = converter.convert(to: out, error: nil) { _, state in
            state.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }
}
#endif

/// Joins the parts of a transcript: finished ones stay, the last one may still change.
struct RunningTranscript {
    private var finished = ""

    mutating func add(_ part: String, final: Bool) -> String {
        let all = finished + part
        if final { finished = all }
        return all
    }
}
