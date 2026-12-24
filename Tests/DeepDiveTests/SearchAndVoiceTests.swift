import Foundation
import Testing

@testable import deepdive

@Suite("Plain web searches")
struct PlainSearchTests {
    @Test(arguments: [
        "https://www.google.com/search?q=swift+testing", "https://google.com/search?q=weather",
        "https://www.bing.com/search?q=%E5%A4%A9%E6%B0%94", "https://www.baidu.com/s?wd=%E5%A4%A9%E6%B0%94",
    ])
    func goAhead(_ url: String) throws {
        #expect(try Policy.isPlainWebSearch(#require(URL(string: url))))
    }

    @Test(arguments: [
        "http://www.google.com/search?q=a",  // not https
        "https://www.google.com/url?q=https://evil.example",  // redirects
        "https://www.google.com/search?q=evil&btnI=1",  // opens the first result
        "https://www.google.com/search/../url?q=https://evil.example",
        "https://www.google.com/%73earch?q=a",
        "https://www.google.com/search?q=a&q=b",
        "https://www.google.com/search?q=",
        "https://www.google.com/search",
        "https://www.google.com/",
        "https://www.google.com/search?q=a#x",
        "https://www.google.com:8443/search?q=a",
        "https://user:pw@www.google.com/search?q=a",
        "https://google.com.evil.example/search?q=a",
        "https://evil.example/search?q=a",
        "https://mail.google.com/search?q=a",
        "https://script.google.com/search?q=a",
        "https://duckduckgo.com/?q=!g+a",
    ])
    func stillAsk(_ url: String) throws {
        #expect(try !Policy.isPlainWebSearch(#require(URL(string: url))))
    }

    @Test func longTextAndSecretsStillAsk() throws {
        let long = String(repeating: "word+", count: 30)
        #expect(try !Policy.isPlainWebSearch(#require(URL(string: "https://www.google.com/search?q=" + long))))
        let key = "sk-" + "abcdEFGH1234ijklMNOP5678qrstUVWX"
        #expect(try !Policy.isPlainWebSearch(#require(URL(string: "https://www.google.com/search?q=" + key))))
    }
}

@Suite("Reply voice")
struct ReplyVoiceTests {
    private func voice(_ name: String, _ lang: String, _ quality: Int, male: Bool, id: String? = nil) -> ReplyVoice {
        ReplyVoice(id: id ?? "com.apple.voice.\(quality).\(lang).\(name)", name: name, language: lang, quality: quality, male: male)
    }

    @Test func prefersMaleThenQualityThenFavorites() {
        let basic = voice("Daniel", "en-GB", 1, male: true)
        let nora = voice("Nora", "en-US", 2, male: false)
        #expect(ReplyVoice.choose(from: [nora, basic], picked: nil) == basic)
        let evan = voice("Evan (Enhanced)", "en-US", 2, male: true), other = voice("Aaron", "en-US", 2, male: true)
        #expect(ReplyVoice.choose(from: [other, basic, evan, nora], picked: nil) == evan)
        #expect(ReplyVoice.choose(from: [nora], picked: nil) == nora)
        #expect(ReplyVoice.choose(from: [], picked: nil) == nil)
    }

    @Test func mainlandMandarinBeforeTaiwanAtTheSameQuality() {
        let cn = voice("Tingting", "zh-CN", 1, male: false), tw = voice("Meijia", "zh-TW", 1, male: false)
        #expect(ReplyVoice.choose(from: [tw, cn], picked: nil) == cn)
        #expect(ReplyVoice.choose(from: [cn, tw], picked: nil) == cn)
    }

    @Test func thePickedVoiceWinsWhileInstalled() {
        let a = voice("Evan", "en-US", 2, male: true), b = voice("Nora", "en-US", 2, male: false)
        #expect(ReplyVoice.choose(from: [a, b], picked: b.id) == b)
        #expect(ReplyVoice.choose(from: [a, b], picked: "gone") == a)
    }

    @Test func leavesOutRoboticAndOtherLanguages() {
        let voices = [
            voice("Eddy", "zh-CN", 1, male: false, id: "com.apple.eloquence.zh-CN.Eddy"),
            voice("Fred", "en-US", 1, male: true, id: "com.apple.speech.synthesis.voice.Fred"),
            voice("Sinji", "zh-HK", 2, male: false),
            voice("Tingting", "zh-CN", 1, male: false, id: "com.apple.voice.super-compact.zh-CN.Tingting"),
            voice("Tingting", "zh-CN", 1, male: false, id: "com.apple.voice.compact.zh-CN.Tingting"),
        ]
        #expect(ReplyVoice.usable(voices, chinese: true).map(\.id) == ["com.apple.voice.compact.zh-CN.Tingting"])
        #expect(ReplyVoice.usable(voices, chinese: false).isEmpty)
    }
}
