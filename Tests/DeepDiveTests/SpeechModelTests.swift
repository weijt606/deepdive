import Testing
@testable import deepdive

@Suite("Speech models")
struct SpeechModelTests {
    @Test func aDictationModelIsUsedFirst() {
        #expect(SpeechInput.availability(dictation: true, model: .downloadable) == .ready)
        #expect(SpeechInput.availability(dictation: true, model: .unavailable) == .ready)
    }

    @Test func aMissingModelIsOfferedForDownload() {
        #expect(SpeechInput.availability(dictation: false, model: .downloadable) == .downloadable)
        #expect(SpeechInput.availability(dictation: nil, model: .downloading(0.4)) == .downloading(0.4))
        #expect(SpeechInput.availability(dictation: false, model: .installed) == .ready)
    }

    @Test func olderSystemsKeepTheDictationHint() {
        #expect(SpeechInput.availability(dictation: false, model: .unavailable) == .noOnDeviceModel)
        #expect(SpeechInput.availability(dictation: nil, model: .unavailable) == .unsupported)
    }

    @Test func finishedPartsStayAndTheLastOneIsReplaced() {
        var t = RunningTranscript()
        #expect(t.add("打开", final: false) == "打开")
        #expect(t.add("打开备忘录，", final: true) == "打开备忘录，")
        #expect(t.add("写", final: false) == "打开备忘录，写")
        #expect(t.add("写买牛奶", final: true) == "打开备忘录，写买牛奶")
    }
}
