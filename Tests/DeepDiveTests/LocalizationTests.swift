import Foundation
import Testing
@testable import deepdive

@Suite("Interface language")
struct LocalizationTests {
    @Test func followsTheFirstPreferredLanguageTheAppHas() {
        #expect(AppLanguage.pick(override: nil, preferred: ["zh-Hans-CN", "en-US"]) == .chinese)
        #expect(AppLanguage.pick(override: nil, preferred: ["en-DE", "zh-Hans-DE"]) == .english)
        #expect(AppLanguage.pick(override: nil, preferred: ["de-DE", "zh-Hant-TW", "en"]) == .chinese)
        #expect(AppLanguage.pick(override: nil, preferred: ["fr-FR"]) == .english)
        #expect(AppLanguage.pick(override: nil, preferred: []) == .english)
    }

    @Test func theOverrideWinsWhenItIsUsable() {
        #expect(AppLanguage.pick(override: "zh", preferred: ["en-US"]) == .chinese)
        #expect(AppLanguage.pick(override: "en", preferred: ["zh-Hans"]) == .english)
        #expect(AppLanguage.pick(override: "xx", preferred: ["zh-Hans"]) == .chinese)
    }

    /// The log file must cut the provider's raw reply in either language: the mark is shared, not repeated.
    @Test func rawAPIRepliesStayOutOfTheLogFile() throws {
        let shown = try #require(APIError(status: 500, body: "private-reply-text").errorDescription)
        #expect(shown.contains("private-reply-text"))
        let logged = try #require(LogPrivacy.forFile(.error, shown))
        #expect(!logged.contains("private-reply-text"))
        #expect(!logged.isEmpty)
    }

    /// Safety word lists are matched against the screen, so they cover both languages whatever the interface shows.
    @Test func safetyWordsDoNotDependOnTheInterfaceLanguage() {
        for label in ["Delete", "删除", "Send", "发送", "Move to Trash", "移到废纸篓"] { #expect(Policy.looksRisky(label)) }
        #expect(VoiceSettings.isVoiceApproval("确认") && VoiceSettings.isVoiceApproval("yes"))
    }
}
