import AppKit
import AVFoundation

/// Which system voice speaks DeepDive's short replies. Automatic prefers a natural male voice.
struct ReplyVoice: Identifiable, Equatable {
    var id: String
    var name: String
    var language: String
    /// 1 basic, 2 enhanced, 3 premium.
    var quality: Int
    var male: Bool

    /// Calm male voices, best first. Most are downloaded in System Settings; see `openDownloads`.
    static let favorites = ["Han", "瀚", "Evan", "Nathan", "Jamie", "Tom", "Lee", "Daniel"]

    static func defaultsKey(chinese: Bool) -> String { chinese ? "replyVoice.zh" : "replyVoice.en" }

    /// The installed voices for a language, without novelty and old robotic ones, best quality first.
    static func installed(chinese: Bool) -> [ReplyVoice] {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
            .map { ReplyVoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue, male: $0.gender == .male) }
        return usable(voices, chinese: chinese)
    }

    static func usable(_ voices: [ReplyVoice], chinese: Bool) -> [ReplyVoice] {
        let good = voices.filter { v in
            // zh-HK voices speak Cantonese; the phrases are Mandarin.
            (chinese ? ["zh-CN", "zh-TW"].contains(v.language) : v.language.hasPrefix("en-"))
                && !v.id.contains(".eloquence.") && !v.id.hasPrefix("com.apple.speech.synthesis.voice.")
        }
        // The same voice can be listed in several sizes: keep the best one.
        var best: [String: ReplyVoice] = [:]
        for v in good {
            let key = v.language + v.name
            if let other = best[key], (other.quality, other.id.contains("super-compact") ? 0 : 1) >= (v.quality, v.id.contains("super-compact") ? 0 : 1) { continue }
            best[key] = v
        }
        return best.values.sorted { ($0.quality, $1.name, $1.id) > ($1.quality, $0.name, $0.id) }
    }

    /// The voice the user picked, if still installed; otherwise a male voice before others, then the better
    /// quality, then Mainland Mandarin, then the favorites.
    static func choose(from voices: [ReplyVoice], picked: String?) -> ReplyVoice? {
        if let picked, let voice = voices.first(where: { $0.id == picked }) { return voice }
        func rank(_ v: ReplyVoice) -> (Int, Int, Int, Int) {
            (v.male ? 1 : 0, v.quality, v.language == "zh-CN" ? 1 : 0, -(favorites.firstIndex { v.name.hasPrefix($0) } ?? favorites.count))
        }
        return voices.max { rank($0) < rank($1) }
    }

    var title: String {
        let grade = switch quality {
        case 3: L(" · premium", " · 高音质")
        case 2: L(" · enhanced", " · 增强")
        default: ""
        }
        // Voice names from macOS can already hold the grade: "Evan (Enhanced)".
        return name.contains("(") || name.contains("（") ? "\(name) · \(language)" : "\(name) · \(language)\(grade)"
    }

    /// Voices are downloaded in the Accessibility settings; apps cannot do it.
    @MainActor static func openDownloads() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
    }
}
