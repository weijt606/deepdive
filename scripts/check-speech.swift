import AVFoundation
import Speech

// Run with scripts/check-speech.sh: recognizes the sentence in an audio file with a model DeepDive downloads.

@MainActor func check(_ file: String, language: String, expect: [String]) async throws -> Bool {
    let models = SpeechModels.shared
    _ = await models.refresh(language)
    print("Before: \(models.state(language))")
    if models.state(language) == .unavailable {
        print("SKIPPED: this machine offers no model for \(language)")
        return true
    }
    var seen: Set<String> = []
    let started = Date()
    if models.state(language) != .installed {
        try await models.download(language) { seen.insert("\(models.state(language))") }
        print("Downloaded in \(Int(Date().timeIntervalSince(started))) s, \(seen.count) progress updates")
    }
    print("After: \(models.state(language))")
    guard models.state(language) == .installed, #available(macOS 26, *) else { return false }

    for round in 1...2 {
        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: file))
        var text = "", updates = 0, over = false
        let session = AnalyzerSession(language: language) { new, done in
            if let new { text = new; updates += 1 }
            if done { over = true }
        }
        // In pieces and in real time, as from a microphone.
        while audio.framePosition < audio.length, let piece = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024) {
            try audio.read(into: piece, frameCount: 1024)
            session.append(piece)
            try await Task.sleep(nanoseconds: UInt64(1024 / audio.processingFormat.sampleRate * 1e9))
        }
        let end = Date()
        session.end()
        while !over, Date().timeIntervalSince(end) < 20 { try await Task.sleep(nanoseconds: 20_000_000) }
        print("Round \(round): “\(text)”, \(updates) updates, \(Int(Date().timeIntervalSince(end) * 1000)) ms after the last sound")
        guard over, expect.allSatisfy(text.contains) else { return false }
    }
    return true
}

Task { @MainActor in
    do {
        let args = CommandLine.arguments
        let good = try await check(args[1], language: args[2], expect: Array(args[3...]))
        print(good ? "Speech check passed" : "Speech check FAILED")
        exit(good ? 0 : 1)
    } catch {
        print("Speech check FAILED: \(error)")
        exit(1)
    }
}
RunLoop.main.run()
