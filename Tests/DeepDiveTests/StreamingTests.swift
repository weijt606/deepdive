import Foundation
import Testing
@testable import deepdive

@Suite("Streamed model replies")
struct StreamingTests {
    /// Text, reasoning, two tool calls whose argument pieces are interleaved, a keep-alive and an event: line.
    static let sample = """
        : keep-alive

        data: {"id":"1","choices":[{"index":0,"delta":{"role":"assistant","content":null,"reasoning_content":"The user wants"}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"reasoning_content":" a note."}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"content":"打开备忘录，"}}]}

        event: message
        data: {"id":"1","choices":[{"index":0,"delta":{"content":"然后新建笔记。"}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"open_app","arguments":""}}]}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"type_text","arguments":"{\\"te"}}]}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"name\\": "}}]}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"function":{"arguments":"xt\\": \\"买牛奶\\"}"}}]}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"Notes\\"}"}}]}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}],"usage":{"total_tokens":9}}

        data: [DONE]


        """

    static let expected: JSON = [
        "role": "assistant",
        "content": "打开备忘录，然后新建笔记。",
        "reasoning_content": "The user wants a note.",
        "usage": ["total_tokens": 9],
        "tool_calls": [
            ["id": "call_a", "type": "function", "function": ["name": "open_app", "arguments": "{\"name\": \"Notes\"}"]],
            ["id": "call_b", "type": "function", "function": ["name": "type_text", "arguments": "{\"text\": \"买牛奶\"}"]],
        ],
    ]

    static func parse(_ chunks: [[UInt8]]) throws -> JSON {
        var p = ChatStreamParser()
        for c in chunks { try p.feed(c) }
        return try p.finish()
    }

    @Test func assemblesTheSameMessageAsTheNonStreamingAPI() throws {
        #expect(try Self.parse([Array(Self.sample.utf8)]) == Self.expected)
    }

    @Test func anySplitBetweenNetworkChunksGivesTheSameMessage() throws {
        let bytes = Array(Self.sample.utf8)
        for cut in 0...bytes.count {
            #expect(try Self.parse([Array(bytes[..<cut]), Array(bytes[cut...])]) == Self.expected, "split at \(cut)")
        }
        // One byte at a time, which also splits the multi-byte Chinese characters.
        #expect(try Self.parse(bytes.map { [$0] }) == Self.expected)
    }

    @Test func crlfAndLoneCRLineEnds() throws {
        let crlf = Array(Self.sample.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        for cut in stride(from: 0, through: crlf.count, by: 7) {
            #expect(try Self.parse([Array(crlf[..<cut]), Array(crlf[cut...])]) == Self.expected)
        }
        // A split right between CR and LF must not count as an extra blank line.
        #expect(try Self.parse(crlf.map { [$0] }) == Self.expected)
        let cr = Array(Self.sample.replacingOccurrences(of: "\n", with: "\r").utf8)
        #expect(try Self.parse([cr]) == Self.expected)
    }

    @Test func reasoningIsNeverPartOfTheReplyText() throws {
        var p = ChatStreamParser()
        try p.feed(Array(Self.sample.utf8))
        #expect(!p.content.contains("user wants"))
        #expect(p.reasoning == "The user wants a note.")
    }

    @Test func eventsWithoutBlankLinesAndDataOverSeveralLines() throws {
        let text = """
            data: {"choices":[{"delta":{"content":"a"}}]}
            data: {"choices":[{"delta":{"content":"b"}}]}
            data: {"choices":
            data: [{"delta":{"content":"c"},"finish_reason":"stop"}]}

            """
        let m = try Self.parse([Array(text.utf8)])
        #expect(m["content"] == "abc")
        #expect(m["tool_calls"] == nil)
    }

    @Test func aFinishReasonWithoutDoneIsComplete() throws {
        let text = #"data: {"choices":[{"delta":{"content":"OK"},"finish_reason":"stop"}]}"#  // no line end either
        #expect(try Self.parse([Array(text.utf8)])["content"] == "OK")
    }

    @Test func aStreamThatBreaksOffIsReported() throws {
        // Nothing arrived: a dropped connection, which the client retries.
        #expect(throws: URLError.self) { try Self.parse([Array(": keep-alive\n\n".utf8)]) }
        // Part of the reply arrived: a plain error, and no tool call is returned to run.
        let partial = """
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"x","function":{"name":"click","arguments":"{\\"element_id\\": 1"}}]}}]}

            """
        #expect(throws: ChatStreamParser.Failure.incomplete) { try Self.parse([Array(partial.utf8)]) }
        #expect(ChatStreamParser.Failure.incomplete.localizedDescription.contains(L("broke off", "断开")))
    }

    @Test func anErrorInTheMiddleOfTheStream() throws {
        let text = """
            data: {"choices":[{"delta":{"content":"Hel"}}]}

            data: {"error":{"message":"Internal error while generating","type":"server_error"}}

            """
        #expect(throws: ChatStreamParser.Failure.server("Internal error while generating")) { try Self.parse([Array(text.utf8)]) }
        let busy = #"data: {"error":{"message":"worker overloaded","code":529}}"# + "\n\n"
        do {
            _ = try Self.parse([Array(busy.utf8)])
            Issue.record("expected an error")
        } catch {
            // A status code in the error becomes an APIError, so the client can retry a busy service.
            #expect((error as? APIError)?.status == 529)
        }
        #expect(throws: ChatStreamParser.Failure.self) { try Self.parse([Array("data: {not json\n\n".utf8)]) }
    }

    @Test func toolCallsWithoutIdsOrIndexesStillGetDistinctIds() throws {
        let text = """
            data: {"choices":[{"delta":{"tool_calls":[{"function":{"name":"wait","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}

            """
        let call = try Self.parse([Array(text.utf8)])["tool_calls"]?.array?.first
        #expect(call?["id"] == "call_0")
        #expect(call?["type"] == "function")
    }

    @Test func liveThoughtHidesThinkBlocks() {
        #expect(LiveThought.visible("<think>plan</think>打开备忘录") == "打开备忘录")
        #expect(LiveThought.visible("先看看<think>still thinking") == "先看看")
        #expect(LiveThought.visible("好的<thi") == "好的")
        #expect(LiveThought.visible("a < b") == "a < b")
    }

    @Test func statusBarUpdatesAreThrottled() {
        let t = Agent.Throttle(interval: 0.1)
        #expect(t.ready(now: 1.0))
        #expect(!t.ready(now: 1.05))
        #expect(t.ready(now: 1.1))
        #expect(!t.ready(now: 1.15))
    }

    @Test func streamingCanBeTurnedOff() {
        let base = ["DEEPDIVE_API_KEY": "k"]
        #expect(LLMConfig.parse(base)?.stream == true)
        #expect(LLMConfig.parse(base.merging(["DEEPDIVE_STREAM": "0"]) { $1 })?.stream == false)
        #expect(LLMConfig.parse(base.merging(["DEEPDIVE_STREAM": "off"]) { $1 })?.stream == false)
        #expect(LLMConfig.parse(base.merging(["DEEPDIVE_STREAM": "1"]) { $1 })?.stream == true)
        // The switch applies to settings saved in the app too.
        let saved = SavedAPISettings(baseURL: "https://app.example/v1", model: "m", vision: false)
        #expect(LLMConfig.resolve(file: ["DEEPDIVE_STREAM": "0"], env: [:], saved: saved, savedKey: "k")?.stream == false)
    }

    @Test func onlyA400AboutStreamingFallsBack() {
        #expect(LLMClient.refusesStreaming(status: 400, body: #"{"error":"stream mode is not supported"}"#))
        #expect(!LLMClient.refusesStreaming(status: 400, body: #"{"error":"bad messages"}"#))
        #expect(!LLMClient.refusesStreaming(status: 500, body: "stream"))
    }
}

@Suite("Streaming limits")
struct StreamingLimitTests {
    @Test func endlessLineIsRefused() {
        var p = ChatStreamParser()
        let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 64 << 10)
        #expect(throws: ChatStreamParser.Failure.self) {
            for _ in 0..<((ChatStreamParser.maxLineBytes >> 16) + 2) { try p.feed(chunk) }
        }
    }

    @Test func tooManyDataLinesAreRefused() {
        var p = ChatStreamParser()
        #expect(throws: ChatStreamParser.Failure.self) {
            for _ in 0...ChatStreamParser.maxPendingLines { try p.feed(Array("data: {\"a\":\n".utf8)) }
        }
    }

    @Test func hugeReplyIsRefused() {
        var p = ChatStreamParser()
        let event = Array("data: {\"choices\":[{\"delta\":{\"content\":\"\(String(repeating: "x", count: 60_000))\"}}]}\n\n".utf8)
        #expect(throws: ChatStreamParser.Failure.self) {
            for _ in 0..<((ChatStreamParser.maxTotalBytes / event.count) + 2) { try p.feed(event) }
        }
    }
}

@Suite("Streaming usage")
struct StreamingUsageTests {
    @Test func usageFromTheLastEventIsKept() throws {
        var p = ChatStreamParser()
        try p.feed(Array("""
        data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}

        data: {"choices":[],"usage":{"prompt_tokens":1200,"completion_tokens":30}}

        data: [DONE]

        """.utf8))
        let m = try p.finish()
        #expect(m["usage"]?["prompt_tokens"] == .number(1200))
        #expect(m["content"]?.string == "ok")
    }
}
