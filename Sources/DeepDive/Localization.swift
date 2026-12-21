import Foundation

/// The app's interface language. Both versions of a text stand side by side at the place that shows it,
/// so there is no resource bundle to ship and a translation cannot go missing at run time.
enum AppLanguage: Equatable {
    case english, chinese

    /// Fixed for the life of the process, like in any other app.
    static let current = pick(override: ProcessInfo.processInfo.environment["DEEPDIVE_UI_LANG"],
                              preferred: Locale.preferredLanguages)

    /// The first of the user's preferred languages that the app has, English if there is none.
    /// `Locale.preferredLanguages` includes the per-app choice in System Settings. The override is for development.
    static func pick(override: String?, preferred: [String]) -> AppLanguage {
        for id in [override].compactMap({ $0 }) + preferred {
            switch id.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
            case "zh": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }
}

/// A text for the user in the interface language. Not for text sent to the model, nor for words that
/// are matched against the screen (the blocklist and risky labels always cover both languages).
func L(_ english: @autoclosure () -> String, _ chinese: @autoclosure () -> String) -> String {
    AppLanguage.current == .chinese ? chinese() : english()
}
