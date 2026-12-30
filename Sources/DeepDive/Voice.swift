import AppKit
import AVFoundation
import Speech

/// Voice settings from ~/.config/deepdive/config.
struct VoiceSettings: Equatable {
    enum TalkKey: String {
        case rightOption = "right_option"
        case rightCommand = "right_command"
        case off
    }

    /// Replies are text on the screen; hearing them as well is opt-in.
    enum SpeakMode: String {
        /// Speak only for tasks that were started by voice.
        case auto
        case on
        case off
    }

    var enabled: Bool
    var talkKey: TalkKey
    /// Speech recognition locale, such as zh-CN or en-US.
    var language: String
    var speak: SpeakMode
    /// Opt-in: risky actions in spoken tasks can also be confirmed by saying "确认" / "yes".
    var confirmByVoice = false

    var chinese: Bool { language.lowercased().hasPrefix("zh") }

    /// The language picked in the app window; it takes precedence over the config file.
    static let languageDefaultsKey = "voiceLanguage"

    static func load() -> VoiceSettings {
        let supported = Set(SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") })
        return from(Config.values(), preferredLanguages: Locale.preferredLanguages, supported: supported,
                    picked: UserDefaults.standard.string(forKey: languageDefaultsKey))
    }

    static func from(_ values: [String: String], preferredLanguages: [String], supported: Set<String> = [], picked: String? = nil) -> VoiceSettings {
        let enabled = values["DEEPDIVE_VOICE"].map { !["0", "false", "no", "off"].contains($0.lowercased()) } ?? true
        let key = values["DEEPDIVE_TALK_KEY"].flatMap { TalkKey(rawValue: $0.lowercased()) } ?? .rightOption
        let speak = values["DEEPDIVE_SPEAK"].flatMap { SpeakMode(rawValue: $0.lowercased()) } ?? .off
        let language = picked ?? values["DEEPDIVE_VOICE_LANG"] ?? defaultLanguage(preferredLanguages, supported: supported)
        let confirm = values["DEEPDIVE_VOICE_CONFIRM"].map { ["1", "true", "yes", "on"].contains($0.lowercased()) } ?? false
        return VoiceSettings(enabled: enabled, talkKey: enabled ? key : .off, language: language, speak: enabled ? speak : .off,
                             confirmByVoice: enabled && confirm)
    }

    /// Whether a spoken answer clearly approves a risky action. Only a plain "确认" or "yes" counts;
    /// silence, anything unclear and anything longer means no.
    static func isVoiceApproval(_ transcript: String) -> Bool {
        let words = transcript.lowercased().unicodeScalars
            .filter { !CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines).union(.symbols).contains($0) }
        return ["确认", "yes"].contains(String(String.UnicodeScalarView(words)))
    }

    /// Picks a recognition locale from the system's preferred languages.
    static func defaultLanguage(_ preferred: [String], supported: Set<String> = []) -> String {
        guard let first = preferred.first?.replacingOccurrences(of: "_", with: "-") else { return "en-US" }
        let lower = first.lowercased()
        if lower.hasPrefix("zh") {
            if lower.contains("hk") { return "zh-HK" }
            if lower.contains("hant") || lower.contains("tw") { return "zh-TW" }
            return "zh-CN"
        }
        if lower.hasPrefix("en") {
            for region in ["GB", "AU", "CA", "IN"] where lower.hasSuffix("-" + region.lowercased()) {
                return "en-" + region
            }
            return "en-US"
        }
        // Other languages: use the system identifier if recognition supports it, else a supported locale of
        // the same language ("fr" → "fr-FR"), else the identifier as is (start() then explains how to change it).
        if supported.contains(first) { return first }
        let language = first.split(separator: "-").first.map(String.init) ?? first
        let sameLanguage = supported.filter { $0.hasPrefix(language + "-") }
        if sameLanguage.contains(language + "-" + language.uppercased()) { return language + "-" + language.uppercased() }
        if let match = sameLanguage.sorted().first { return match }
        return first
    }

    /// Languages offered in the picker.
    static let languageChoices: [(id: String, name: String)] = [
        ("zh-CN", "中文（普通话）"), ("zh-TW", "中文（台湾）"), ("zh-HK", "粤语"), ("en-US", "English (US)"), ("en-GB", "English (UK)"),
    ]

    /// The menu's choices, with `current` added when it is not one of them (a system language such as fr-FR).
    static func languageChoices(including current: String) -> [(id: String, name: String)] {
        languageChoices.contains { $0.id == current } ? languageChoices : languageChoices + [(current, current)]
    }

    static func languageName(_ id: String) -> String {
        languageChoices.first { $0.id == id }?.name ?? id
    }

    var talkKeyName: String {
        switch talkKey {
        case .rightOption: L("Right Option", "右 Option")
        case .rightCommand: L("Right Command", "右 Command")
        case .off: ""
        }
    }
}

/// Turns hold-to-talk key presses into begin / end / cancel events.
///
/// The key is a modifier, so holding it types nothing into the app in front. Pressing any other key while
/// it is held means the user is typing a shortcut, so the recording is cancelled; so is a short tap.
struct TalkKeyDetector {
    /// `tap`: released too quickly to be speech, with nothing else pressed (the user may not know to hold it).
    enum Event: Equatable { case begin, end, cancel, tap }

    let keyCode: Int64
    /// Device-dependent flag bit of this physical key (NX_DEVICERALTKEYMASK, NX_DEVICERCMDKEYMASK).
    let deviceMask: UInt64
    var minHold: TimeInterval = 0.3
    private(set) var downAt: TimeInterval?

    init?(_ key: VoiceSettings.TalkKey) {
        switch key {
        case .rightOption: keyCode = 61; deviceMask = 0x40
        case .rightCommand: keyCode = 54; deviceMask = 0x10
        case .off: return nil
        }
    }

    private static let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]

    mutating func flagsChanged(keyCode code: Int64, flags: CGEventFlags, time: TimeInterval) -> Event? {
        let held = flags.rawValue & deviceMask != 0
        if code == keyCode {
            if held, downAt == nil {
                // Only start when this is the only modifier down.
                let own: CGEventFlags = keyCode == 61 ? .maskAlternate : .maskCommand
                guard flags.intersection(Self.modifiers).subtracting(own).isEmpty else { return nil }
                downAt = time
                return .begin
            }
            if !held, let start = downAt {
                downAt = nil
                return time - start >= minHold ? .end : .tap
            }
            return nil
        }
        // Another modifier went down while talking: it's a shortcut, not speech.
        if downAt != nil, !flags.intersection(Self.modifiers).subtracting(keyCode == 61 ? .maskAlternate : .maskCommand).isEmpty {
            downAt = nil
            return .cancel
        }
        return nil
    }

    mutating func keyDown() -> Event? {
        otherInput()
    }

    /// Any other key, mouse click or scroll while the key is held cancels the recording.
    /// Forgets a held key whose release may have been missed (the event tap was briefly disabled).
    mutating func reset() -> Event? {
        guard downAt != nil else { return nil }
        downAt = nil
        return .cancel
    }

    mutating func otherInput() -> Event? {
        guard downAt != nil else { return nil }
        downAt = nil
        return .cancel
    }
}

/// On-device speech recognition. Audio never leaves the Mac: recognition is refused when no on-device model exists.
@MainActor
final class SpeechInput {
    enum Failure: LocalizedError {
        case unsupported(String)
        case noOnDeviceModel(String)
        /// DeepDive can download the model itself; `running` while it does.
        case notDownloaded(String, running: Bool)
        case noMicrophone

        var errorDescription: String? {
            switch self {
            case .unsupported(let lang):
                L("macOS has no speech recognition for \(lang). Set another language with DEEPDIVE_VOICE_LANG in the config file, for example zh-CN or en-US.", "系统不支持 \(lang) 的语音识别。可以在配置文件里用 DEEPDIVE_VOICE_LANG 换一种语言，例如 zh-CN 或 en-US。")
            case .noOnDeviceModel(let lang):
                L("This Mac has no on-device speech model for \(lang) yet. Turn on Dictation in System Settings → Keyboard → Dictation, choose this language, wait for the model to download and try again. DeepDive only uses on-device recognition and never sends recordings over the network.", "这台 Mac 还没有 \(lang) 的离线语音识别模型。请在 系统设置 → 键盘 → 听写 里打开听写并选择这个语言，等模型下载完再试。DeepDive 只用本机识别，不会把录音发到网上。")
            case .notDownloaded(let lang, let running):
                running ? L("The speech model for \(VoiceSettings.languageName(lang)) is still downloading. Try again when it is done.", "\(VoiceSettings.languageName(lang))语音模型还在下载，下载完再试。")
                    : L("The speech model for \(VoiceSettings.languageName(lang)) is not on this Mac yet. Click Download in the DeepDive window.", "这台 Mac 还没有\(VoiceSettings.languageName(lang))语音模型。请在 DeepDive 窗口里点“下载”。")
            case .noMicrophone:
                L("No usable microphone was found.", "没有找到可用的麦克风。")
            }
        }

        /// A short version for the status bar.
        var short: String {
            switch self {
            case .unsupported(let lang): L("No speech recognition for \(VoiceSettings.languageName(lang))", "系统不支持 \(VoiceSettings.languageName(lang)) 语音识别")
            case .noOnDeviceModel(let lang): L("No on-device speech model for \(VoiceSettings.languageName(lang)) yet", "还没有\(VoiceSettings.languageName(lang))离线识别模型")
            case .notDownloaded(_, let running): running ? L("The speech model is still downloading", "语音模型还在下载") : L("Download the speech model in the DeepDive window first", "请先在 DeepDive 窗口里下载语音模型")
            case .noMicrophone: L("No microphone found", "没有找到麦克风")
            }
        }
    }

    /// A fresh engine per recording, so a changed input device (AirPods, USB mic) never meets a stale format.
    private var engine: AVAudioEngine?
    /// Kept between recordings: creating a recognizer takes time.
    private var loaded: (language: String, recognizer: SFSpeechRecognizer)?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    /// Used instead of `recognition` for languages whose model DeepDive downloaded (see SpeechModel.swift).
    private var analyzer: SpeechSession?
    private var transcript = ""
    /// Recognition already ended (final result, error or time limit), so finish() need not wait.
    private var ended = false
    private var waiter: CheckedContinuation<String, Never>?
    /// Incremented per recording, so late callbacks from an earlier one are ignored.
    private var session = 0

    /// Asks for speech recognition and microphone access. Returns an error message, or nil when both are granted.
    enum Availability: Equatable {
        case ready, noOnDeviceModel, unsupported, downloadable
        case downloading(Double)
    }

    /// Whether this Mac can recognize the language on-device. Needs no permission.
    static func availability(_ language: String) -> Availability {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language))
        return availability(dictation: recognizer?.supportsOnDeviceRecognition, model: SpeechModels.shared.state(language))
    }

    /// `dictation`: whether the Dictation model is there; nil if macOS has none for the language.
    nonisolated static func availability(dictation: Bool?, model: SpeechModels.State) -> Availability {
        if dictation == true { return .ready }
        return switch model {
        case .installed: .ready
        case .downloadable: .downloadable
        case .downloading(let fraction): .downloading(fraction)
        case .unavailable: dictation == nil ? .unsupported : .noOnDeviceModel
        }
    }

    nonisolated static let noMicrophoneAccess = L("No microphone permission. Allow DeepDive in System Settings → Privacy & Security → Microphone.",
                                                  "没有麦克风权限。请在 系统设置 → 隐私与安全性 → 麦克风 里允许 DeepDive。")

    nonisolated static func authorize() async -> String? {
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined {
            speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        }
        guard speech == .authorized else {
            return L("No speech recognition permission. Allow DeepDive in System Settings → Privacy & Security → Speech Recognition.", "没有语音识别权限。请在 系统设置 → 隐私与安全性 → 语音识别 里允许 DeepDive。")
        }
        var mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            mic = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard mic else {
            return noMicrophoneAccess
        }
        return nil
    }

    /// Loads the recognizer and the audio system ahead of the first recording; loading them after the talk key
    /// went down cost the first words. The audio engine is never started here, so nothing is recorded.
    /// Does nothing before microphone access was granted.
    func warmUp(language: String) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        Task.detached(priority: .utility) {
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language))
            _ = recognizer?.supportsOnDeviceRecognition
            let engine = AVAudioEngine()
            if engine.inputNode.outputFormat(forBus: 0).sampleRate > 0 { engine.prepare() }
            await self.keep(recognizer, for: language)
        }
    }

    private func keep(_ recognizer: SFSpeechRecognizer?, for language: String) {
        guard let recognizer else { return }
        loaded = (language, recognizer)
    }

    /// `onLevels` receives the input loudness, 0...1, one value per `Waveform.step` seconds of sound. Its first
    /// call means that the microphone delivers sound.
    func start(language: String, onPartial: @escaping @MainActor (String) -> Void,
               onLevels: @escaping @MainActor ([Float]) -> Void = { _ in }) throws {
        cancel()
        let known = loaded?.language == language ? loaded?.recognizer : nil
        let recognizer = known ?? SFSpeechRecognizer(locale: Locale(identifier: language))
        keep(recognizer, for: language)
        switch Self.availability(dictation: recognizer?.supportsOnDeviceRecognition, model: SpeechModels.shared.state(language)) {
        case .ready: break
        case .unsupported: throw Failure.unsupported(language)
        case .noOnDeviceModel: throw Failure.noOnDeviceModel(language)
        case .downloadable: throw Failure.notDownloaded(language, running: false)
        case .downloading: throw Failure.notDownloaded(language, running: true)
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noMicrophone }
        let id = session
        let update: @MainActor (String?, Bool) -> Void = { [weak self] text, done in
            guard let self, self.session == id else { return }
            if let text {
                self.transcript = text
                onPartial(text)
            }
            if done {
                // Recognition is over (time limit or error): the microphone has nothing left to do.
                self.ended = true
                self.stopAudio()
                self.deliver()
            }
        }
        let append: (AVAudioPCMBuffer) -> Void
        let begin: () -> Void
        if let recognizer, recognizer.supportsOnDeviceRecognition {
            guard recognizer.isAvailable else { throw Failure.unsupported(language) }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            append = { request.append($0) }
            begin = {
                self.request = request
                self.recognition = recognizer.recognitionTask(with: request) { result, error in
                    let text = result?.bestTranscription.formattedString
                    let done = (result?.isFinal ?? false) || error != nil
                    Task { @MainActor in update(text, done) }
                }
            }
        } else {
            guard let session = Self.analyzerSession(language, onUpdate: update) else { throw Failure.noOnDeviceModel(language) }
            analyzer = session
            append = { session.append($0) }
            begin = {}
        }
        var waited = 0
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            append(buffer)
            let levels = Self.levels(of: buffer)
            let silent = Self.isDigitalSilence(buffer)
            Task { @MainActor in
                guard let self, self.session == id, self.engine != nil else { return }
                // A microphone that is still turning on delivers zeros. A muted one does too: don't wait forever.
                if silent, waited < 5 { waited += 1; return }
                waited = 5
                onLevels(levels)
            }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            endSession()
            throw error
        }

        self.engine = engine
        transcript = ""
        ended = false
        begin()
    }

    private static func analyzerSession(_ language: String, onUpdate: @escaping @MainActor (String?, Bool) -> Void) -> SpeechSession? {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return AnalyzerSession(language: language, onUpdate: onUpdate) }
        #endif
        return nil
    }

    /// Loudness of each `Waveform.step` of a buffer (at least one value).
    nonisolated static func levels(of buffer: AVAudioPCMBuffer) -> [Float] {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return [0] }
        let n = Int(buffer.frameLength)
        let parts = max(1, Int((Double(n) / buffer.format.sampleRate / Waveform.step).rounded()))
        return (0..<parts).map { part in
            let range = (n * part / parts)..<(n * (part + 1) / parts)
            guard !range.isEmpty else { return 0 }
            var sum: Float = 0
            for i in range { sum += samples[i] * samples[i] }
            return loudness(rms: (sum / Float(range.count)).squareRoot())
        }
    }

    nonisolated static func isDigitalSilence(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let samples = buffer.floatChannelData?[0] else { return true }
        return (0..<Int(buffer.frameLength)).allSatisfy { samples[$0] == 0 }
    }

    /// Maps -50...-10 dBFS to 0...1.
    nonisolated static func loudness(rms: Float) -> Float {
        let db = 20 * log10(max(rms, 1e-6))
        return min(1, max(0, (db + 50) / 40))
    }

    /// Stops recording and returns the final transcript. Waits at most 2 seconds for it, or 5 with a downloaded
    /// model, which may still be loading during the first recording.
    func finish() async -> String {
        guard recognition != nil || analyzer != nil else { return transcript }
        let limit: UInt64 = analyzer == nil ? 2 : 5
        stopAudio()
        request?.endAudio()
        analyzer?.end()
        if !ended {
            let id = session
            _ = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
                waiter = c
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: limit * 1_000_000_000)
                    if self.session == id { self.deliver() }
                }
            }
        }
        let text = transcript
        endSession()
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        stopAudio()
        endSession()
        deliver()
    }

    private func endSession() {
        recognition?.cancel()
        recognition = nil
        request = nil
        analyzer?.cancel()
        analyzer = nil
        session += 1
    }

    private func deliver() {
        let w = waiter
        waiter = nil
        w?.resume(returning: transcript)
    }

    private func stopAudio() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }
}

/// Short spoken status lines, off unless DEEPDIVE_SPEAK is set. Only fixed phrases are spoken, never screen content or typed text.
@MainActor
final class Speaker {
    enum Phrase: CaseIterable {
        case ok, done, stopped, failed, outOfSteps, needConfirm, question, notHeard, confirmByVoice, sample
    }

    private let synth = AVSpeechSynthesizer()
    private let chinese: Bool
    private var voice: AVSpeechSynthesisVoice?
    private var loaded = false

    init(chinese: Bool) {
        self.chinese = chinese
    }

    /// Looks the voice up again before the next phrase (another one was picked or installed).
    func reloadVoice() {
        loaded = false
    }

    private func currentVoice() -> AVSpeechSynthesisVoice? {
        if !loaded {
            let picked = UserDefaults.standard.string(forKey: ReplyVoice.defaultsKey(chinese: chinese))
            voice = ReplyVoice.choose(from: ReplyVoice.installed(chinese: chinese), picked: picked)
                .flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
                ?? AVSpeechSynthesisVoice(language: chinese ? "zh-CN" : "en-US")
            loaded = true
        }
        return voice
    }

    func say(_ phrase: Phrase) {
        synth.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: Self.text(phrase, chinese: chinese))
        utterance.voice = currentVoice()
        // A little slower and lower than the default: calmer.
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
        utterance.pitchMultiplier = 0.92
        synth.speak(utterance)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
    }

    /// Speaks a phrase and returns once it has been said (at most 12 seconds), so the microphone
    /// does not pick up DeepDive's own voice.
    func sayAndWait(_ phrase: Phrase) async {
        say(phrase)
        try? await Task.sleep(nanoseconds: 150_000_000)
        for _ in 0..<240 where synth.isSpeaking && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
    }

    nonisolated static func text(_ phrase: Phrase, chinese: Bool) -> String {
        switch phrase {
        case .ok: chinese ? "好的" : "On it"
        case .done: chinese ? "完成了" : "Done"
        case .stopped: chinese ? "已停止" : "Stopped"
        case .failed: chinese ? "出错了，请看窗口" : "Something went wrong, see the window"
        case .outOfSteps: chinese ? "步数用完了，先停在这里" : "Out of steps, stopping here"
        case .needConfirm: chinese ? "需要你确认" : "Please confirm"
        case .question: chinese ? "我有个问题" : "I have a question"
        case .notHeard: chinese ? "没听清，请再说一次" : "Sorry, I didn't catch that"
        case .sample: chinese ? "好的，交给我吧，完成后告诉你。" : "Sure, leave it to me. I'll tell you when it's done."
        case .confirmByVoice: chinese ? "需要你确认。要执行请说：确认。说别的或不说话都会取消。" : "Please confirm. Say yes to go ahead. Anything else, or silence, cancels."
        }
    }
}
