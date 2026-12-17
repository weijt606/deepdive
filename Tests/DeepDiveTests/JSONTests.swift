import Foundation
import Testing

@testable import deepdive

@Suite("JSON")
struct JSONTests {
    @Test func parsesToolCallArguments() throws {
        let args = try #require(JSON.parse(#"{"element_id": 12, "double": true, "text": "你好"}"#))
        #expect(args["element_id"]?.int == 12)
        #expect(args["double"]?.bool == true)
        #expect(args["text"]?.string == "你好")
    }

    @Test func toleratesStringNumbersFromModels() throws {
        let args = try #require(JSON.parse(#"{"element_id": "7", "seconds": "1.5"}"#))
        #expect(args["element_id"]?.int == 7)
        #expect(args["seconds"]?.double == 1.5)
    }

    @Test func roundTripsAssistantMessage() throws {
        let original: JSON = [
            "role": "assistant",
            "content": nil,
            "reasoning_content": "thinking",
            "tool_calls": [["id": "call_1", "type": "function",
                            "function": ["name": "click", "arguments": "{\"element_id\":3}"]]],
        ]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(JSON.self, from: data)
        #expect(decoded == original)
    }

    @Test func encodesWholeNumbersAsIntegers() throws {
        let data = try JSONEncoder().encode(JSON.number(30))
        #expect(String(decoding: data, as: UTF8.self) == "30")
    }

    @Test func invalidJSONReturnsNil() {
        #expect(JSON.parse("{not json") == nil)
    }
}

@Suite("Model output")
struct ModelOutputTests {
    @Test func stripsThinkingBlocks() {
        #expect(Agent.stripThinking("<think>plan…</think>\n好的，已完成。") == "好的，已完成。")
        #expect(Agent.stripThinking("no tags") == "no tags")
    }
}
