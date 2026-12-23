import CoreGraphics
import Foundation
import Testing

@testable import deepdive

@Suite("Voice settings")
struct VoiceSettingsTests {
    @Test func defaults() {
        let v = VoiceSettings.from([:], preferredLanguages: ["zh-Hans-CN"])
        #expect(v == VoiceSettings(enabled: true, talkKey: .rightOption, language: "zh-CN", speak: .off))
        #expect(v.chinese)
    }

    @Test func turningVoiceOffDisablesKeyAndSpeech() {
        let v = VoiceSettings.from(["DEEPDIVE_VOICE": "0", "DEEPDIVE_SPEAK": "on"], preferredLanguages: ["en-US"])
        #expect(!v.enabled)
        #expect(v.talkKey == .off)
        #expect(v.speak == .off)
    }

    @Test func explicitValues() {
        let v = VoiceSettings.from(
            ["DEEPDIVE_TALK_KEY": "Right_Command", "DEEPDIVE_SPEAK": "off", "DEEPDIVE_VOICE_LANG": "ja-JP"],
            preferredLanguages: ["en-US"])
        #expect(v.talkKey == .rightCommand)
        #expect(v.speak == .off)
        #expect(v.language == "ja-JP")
        #expect(!v.chinese)
    }

    @Test func spokenRepliesAreOptIn() {
        #expect(VoiceSettings.from([:], preferredLanguages: ["en-US"]).speak == .off)
        #expect(VoiceSettings.from(["DEEPDIVE_SPEAK": "auto"], preferredLanguages: ["en-US"]).speak == .auto)
        #expect(VoiceSettings.from(["DEEPDIVE_SPEAK": "on"], preferredLanguages: ["en-US"]).speak == .on)
    }

    @Test func voiceConfirmationIsOptIn() {
        #expect(!VoiceSettings.from([:], preferredLanguages: ["zh-CN"]).confirmByVoice)
        #expect(VoiceSettings.from(["DEEPDIVE_VOICE_CONFIRM": "1"], preferredLanguages: ["zh-CN"]).confirmByVoice)
        // Turning voice off turns voice confirmation off too.
        #expect(!VoiceSettings.from(["DEEPDIVE_VOICE_CONFIRM": "1", "DEEPDIVE_VOICE": "0"], preferredLanguages: ["zh-CN"]).confirmByVoice)
    }

    @Test(arguments: ["确认", "确认。", " 确认！", "Yes", "yes.", "YES!"])
    func clearApprovalCounts(_ heard: String) {
        #expect(VoiceSettings.isVoiceApproval(heard))
    }

    @Test(arguments: ["", "嗯", "不确认", "确认吗", "取消", "确认一下再说", "no", "yes but wait", "yeah", "OK", "确定吧", "确认执行", "confirm"])
    func anythingElseCancels(_ heard: String) {
        #expect(!VoiceSettings.isVoiceApproval(heard))
    }

    @Test func languageMenuKeepsAnUnlistedCurrentLanguage() {
        let listed = VoiceSettings.languageChoices(including: "zh-CN")
        #expect(listed.map(\.id) == VoiceSettings.languageChoices.map(\.id))
        let extra = VoiceSettings.languageChoices(including: "fr-FR")
        #expect(extra.count == VoiceSettings.languageChoices.count + 1)
        #expect(extra.last?.id == "fr-FR")
    }

    @Test func languagePickedInTheAppWins() {
        let v = VoiceSettings.from(["DEEPDIVE_VOICE_LANG": "en-US"], preferredLanguages: ["en-US"], picked: "zh-CN")
        #expect(v.language == "zh-CN")
        #expect(VoiceSettings.languageName("zh-CN") == "中文（普通话）")
        #expect(VoiceSettings.languageName("xx-YY") == "xx-YY")
    }

    @Test func unknownValuesFallBackToDefaults() {
        let v = VoiceSettings.from(["DEEPDIVE_TALK_KEY": "space", "DEEPDIVE_SPEAK": "loud"], preferredLanguages: ["en-GB"])
        #expect(v.talkKey == .rightOption)
        #expect(v.speak == .off)
    }

    @Test(arguments: [
        (["zh-Hans-CN"], "zh-CN"), (["zh-Hans-DE"], "zh-CN"), (["zh-Hant-TW"], "zh-TW"), (["zh-Hant-HK"], "zh-HK"),
        (["en-US"], "en-US"), (["en-GB"], "en-GB"), (["en-CN"], "en-US"), (["en"], "en-US"),
        (["de-DE"], "de-DE"), ([], "en-US"),
    ])
    func defaultLanguage(preferred: [String], expected: String) {
        #expect(VoiceSettings.defaultLanguage(preferred) == expected)
    }

    @Test(arguments: [
        (["fr"], "fr-FR"), (["fr-CA"], "fr-CA"), (["ja"], "ja-JP"), (["de-LU"], "de-DE"), (["xx"], "xx"),
    ])
    func bareLanguagesPickASupportedLocale(preferred: [String], expected: String) {
        let supported: Set<String> = ["fr-BE", "fr-CA", "fr-FR", "ja-JP", "de-AT", "de-DE"]
        #expect(VoiceSettings.defaultLanguage(preferred, supported: supported) == expected)
    }
}

@Suite("Hold-to-talk key")
struct TalkKeyTests {
    static let rightOption = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
    static let leftOption = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)

    @Test func holdAndRelease() {
        var d = TalkKeyDetector(.rightOption)!
        #expect(d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10) == .begin)
        #expect(d.flagsChanged(keyCode: 61, flags: [], time: 11.2) == .end)
    }

    @Test func shortTapIsReportedAsTap() {
        var d = TalkKeyDetector(.rightOption)!
        #expect(d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10) == .begin)
        #expect(d.flagsChanged(keyCode: 61, flags: [], time: 10.1) == .tap)
    }

    @Test func typingAKeyWhileHeldCancels() {
        var d = TalkKeyDetector(.rightOption)!
        _ = d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10)
        #expect(d.keyDown() == .cancel)
        #expect(d.flagsChanged(keyCode: 61, flags: [], time: 12) == nil)
    }

    @Test func mouseOrScrollWhileHeldCancels() {
        var d = TalkKeyDetector(.rightOption)!
        _ = d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10)
        #expect(d.otherInput() == .cancel)
        #expect(d.flagsChanged(keyCode: 61, flags: [], time: 12) == nil)
        #expect(d.otherInput() == nil)
    }

    @Test func resetAfterLostReleaseCancels() {
        var d = TalkKeyDetector(.rightOption)!
        #expect(d.reset() == nil)
        _ = d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10)
        #expect(d.reset() == .cancel)
        #expect(d.reset() == nil)
        // The next hold works normally.
        #expect(d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 20) == .begin)
    }

    @Test func otherModifierWhileHeldCancels() {
        var d = TalkKeyDetector(.rightOption)!
        _ = d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10)
        let withShift = Self.rightOption.union(.maskShift)
        #expect(d.flagsChanged(keyCode: 56, flags: withShift, time: 10.5) == .cancel)
    }

    @Test func doesNotStartWhenAnotherModifierIsDown() {
        var d = TalkKeyDetector(.rightOption)!
        let flags = Self.rightOption.union(.maskCommand)
        #expect(d.flagsChanged(keyCode: 61, flags: flags, time: 10) == nil)
        #expect(d.keyDown() == nil)
    }

    @Test func leftOptionDoesNothing() {
        var d = TalkKeyDetector(.rightOption)!
        #expect(d.flagsChanged(keyCode: 58, flags: Self.leftOption, time: 10) == nil)
        #expect(d.flagsChanged(keyCode: 58, flags: [], time: 11) == nil)
    }

    @Test func releaseIsDetectedWhileLeftOptionStillHeld() {
        var d = TalkKeyDetector(.rightOption)!
        _ = d.flagsChanged(keyCode: 61, flags: Self.rightOption, time: 10)
        // Right Option released while left Option is down: the device bit for the right key is gone.
        #expect(d.flagsChanged(keyCode: 61, flags: Self.leftOption, time: 11) == .end)
    }

    @Test func rightCommand() {
        var d = TalkKeyDetector(.rightCommand)!
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10)
        #expect(d.flagsChanged(keyCode: 54, flags: flags, time: 1) == .begin)
        #expect(d.flagsChanged(keyCode: 54, flags: [], time: 2) == .end)
    }

    @Test func offHasNoDetector() {
        #expect(TalkKeyDetector(.off) == nil)
    }
}

@Suite("Spoken feedback and interrupts")
struct SpokenFeedbackTests {
    @Test func everyPhraseHasBothLanguages() {
        for phrase in Speaker.Phrase.allCases {
            let zh = Speaker.text(phrase, chinese: true)
            let en = Speaker.text(phrase, chinese: false)
            #expect(!zh.isEmpty && !en.isEmpty && zh != en)
        }
    }

    @Test func outcomesMapToPhrases() {
        #expect(AppModel.phrase(for: .finished) == .done)
        #expect(AppModel.phrase(for: .stopped) == .stopped)
        #expect(AppModel.phrase(for: .failed) == .failed)
        #expect(AppModel.phrase(for: .outOfSteps) == .outOfSteps)
    }

    @Test func statusBarTextIsOneShortLine() {
        #expect(AppModel.oneLine("完成了\n第二行") == "完成了")
        let long = String(repeating: "很", count: 200)
        let short = AppModel.oneLine(long, limit: 10)
        #expect(short.count == 10 && short.hasSuffix("…"))
    }

    @Test func theReplyIsShownInFull() {
        #expect(AppModel.reply("**完成了**\n\n  - 第二行 `x`") == "完成了\n- 第二行 x")
        #expect(!AppModel.reply(" \n").isEmpty)
        let long = AppModel.reply(String(repeating: "很", count: 900))
        #expect(long.count == 400 && long.hasSuffix("…"))
    }

    @Test func longerRepliesStayLonger() {
        #expect(AppModel.readingTime("完成") == 5)
        let some = AppModel.readingTime(String(repeating: "字", count: 50))
        #expect(some > 9 && some < 12)
        // Ten full lines of Chinese must be readable: at least 7 characters a second would be too fast.
        #expect(AppModel.readingTime(String(repeating: "字", count: 300)) >= 300.0 / 7)
        #expect(AppModel.readingTime(String(repeating: "字", count: 400)) == 45)
    }

    @Test func theStatusBarAvoidsTheQuickPanel() {
        let screen = NSRect(x: 0, y: 0, width: 1500, height: 900)
        let top = HUDController.origin(in: screen, below: nil)
        #expect(top == NSPoint(x: 440, y: 660))
        #expect(HUDController.origin(in: screen, below: NSRect(x: 1100, y: 600, width: 360, height: 290)) == top)
        #expect(HUDController.origin(in: screen, below: NSRect(x: 600, y: 600, width: 360, height: 290)) == NSPoint(x: 440, y: 360))
    }

    @Test func loudnessIsClamped() {
        #expect(SpeechInput.loudness(rms: 0) == 0)
        #expect(SpeechInput.loudness(rms: 1) == 1)
        let mid = SpeechInput.loudness(rms: 0.01)  // -40 dBFS
        #expect(mid > 0.2 && mid < 0.3)
    }

    @Test func taskMessages() {
        #expect(Agent.taskMessage("打开备忘录", interrupting: false) == "Task: 打开备忘录")
        let interrupt = Agent.taskMessage("改成写到提醒事项", interrupting: true)
        #expect(interrupt.hasPrefix("Task: 改成写到提醒事项\n"))
        #expect(interrupt.contains("interrupted"))
    }
}
