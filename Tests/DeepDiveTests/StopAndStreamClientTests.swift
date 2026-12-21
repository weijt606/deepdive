import AppKit
import Foundation
import Testing
@testable import deepdive

/// LLMClient against a local mock server, and stopping in the middle of long actions.
/// Serialized: the timing checks should not compete with each other for the CPU.
@Suite("Streaming client and stopping mid-action", .serialized)
struct StopAndStreamClientTests {
    static func client(_ server: MockServer, stream: Bool = true) -> LLMClient {
        LLMClient(config: LLMConfig(apiKey: "test-key", baseURL: server.baseURL, model: "m", vision: false, stream: stream))
    }

    static let streamed = [
        #"data: {"choices":[{"delta":{"content":"Hello"}}]}"# + "\n\n",
        #"data: {"choices":[{"delta":{"content":", world"}}]}"# + "\n\n",
        #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"finish","arguments":"{\"summary\":\"ok\"}"}}]},"finish_reason":"tool_calls"}]}"# + "\n\n",
        "data: [DONE]\n\n",
    ]

    static let plainReply = #"{"choices":[{"message":{"role":"assistant","content":"plain"}}]}"#

    @Test func streamsTextAsItArrivesAndReturnsTheWholeMessage() async throws {
        let server = try await MockServer([.init(chunks: Self.streamed, delay: 0.02)])
        defer { server.stop() }
        let seen = Box<[String]>([])
        let message = try await Self.client(server).chat(messages: [["role": "user", "content": "hi"]], tools: [],
                                                         onText: { seen.value.append($0) })
        #expect(message["content"] == "Hello, world")
        #expect(message["tool_calls"]?.array?.first?["function"]?["name"] == "finish")
        #expect(seen.value == ["Hello", "Hello, world"])
        let request = try #require(server.requests.first)
        #expect(request.contains("\"stream\":true"))
        #expect(request.lowercased().contains("authorization: bearer test-key"))
    }

    @Test func aPlainJSONReplyIsAcceptedToo() async throws {
        let server = try await MockServer([.init(contentType: "application/json", chunks: [Self.plainReply])])
        defer { server.stop() }
        #expect(try await Self.client(server).chat(messages: [], tools: [])["content"] == "plain")
    }

    @Test func aProviderThatRefusesStreamingIsAskedAgainWithoutIt() async throws {
        let server = try await MockServer([
            .init(status: 400, contentType: "application/json", chunks: [#"{"error":{"message":"stream is not supported"}}"#]),
            .init(contentType: "application/json", chunks: [Self.plainReply]),
        ])
        defer { server.stop() }
        let client = Self.client(server)
        #expect(try await client.chat(messages: [], tools: [])["content"] == "plain")
        #expect(try await client.chat(messages: [], tools: [])["content"] == "plain")
        let bodies = server.requests
        #expect(bodies.count == 3)
        #expect(bodies[0].contains("\"stream\":true"))
        // Remembered: the next request doesn't try streaming again.
        #expect(bodies[1].contains("\"stream\":false") && bodies[2].contains("\"stream\":false"))
    }

    @Test func streamingCanBeSwitchedOff() async throws {
        let server = try await MockServer([.init(contentType: "application/json", chunks: [Self.plainReply])])
        defer { server.stop() }
        _ = try await Self.client(server, stream: false).chat(messages: [], tools: [])
        #expect(server.requests.first?.contains("\"stream\":false") == true)
    }

    /// The benchmark's meter sees streamed and plain replies alike, and a retried request only once.
    @Test func theUsageMeterCountsStreamedAndPlainReplies() async throws {
        let usage = #"{"prompt_tokens":100,"completion_tokens":7}"#
        var streamed = Self.streamed
        streamed.insert(#"data: {"choices":[],"usage":"# + usage + "}\n\n", at: 3)
        let plain = #"{"choices":[{"message":{"role":"assistant","content":"plain"}}],"usage":"# + usage + "}"
        let server = try await MockServer([
            .init(status: 529, contentType: "application/json", headers: ["Retry-After": "0"], chunks: [#"{"error":"worker overloaded"}"#]),
            .init(chunks: streamed),
            .init(contentType: "application/json", chunks: [plain]),
        ])
        defer { server.stop() }
        let client = Self.client(server), meter = UsageMeter()
        client.meter = meter
        _ = try await client.chat(messages: [], tools: [])
        #expect(meter.modelCalls == 1 && meter.toolCalls == 1)
        _ = try await client.chat(messages: [], tools: [])
        #expect(meter.modelCalls == 2)
        #expect(meter.promptTokens == 200)
        #expect(meter.completionTokens == 14)
    }

    @Test func aBusyServiceIsStillRetried() async throws {
        let server = try await MockServer([
            .init(status: 529, contentType: "application/json", headers: ["Retry-After": "0"], chunks: [#"{"error":"worker overloaded"}"#]),
            .init(chunks: Self.streamed),
        ])
        defer { server.stop() }
        let retries = Box(0)
        let message = try await Self.client(server).chat(messages: [], tools: [], onRetry: { _, _, _ in retries.value += 1 })
        #expect(message["content"] == "Hello, world")
        #expect(retries.value == 1)
    }

    @Test func aStreamThatBreaksOffMidReplyIsAnError() async throws {
        let server = try await MockServer([.init(chunks: Array(Self.streamed.prefix(2)))])
        defer { server.stop() }
        await #expect(throws: ChatStreamParser.Failure.incomplete) { try await Self.client(server).chat(messages: [], tools: []) }
    }

    // MARK: - Stopping

    /// Runs `work` in a task, cancels it once `started` is true (or after `after` seconds), and returns how long
    /// the task took to end after the cancel, plus its error.
    static func cancel(after: TimeInterval, when started: Box<Bool>? = nil,
                       _ work: @escaping @Sendable () async throws -> Void) async -> (seconds: TimeInterval, error: Error?) {
        let task = Task.detached { () -> Error? in
            do { try await work(); return nil } catch { return error }
        }
        let deadline = Date().addingTimeInterval(5)
        try? await Task.sleep(nanoseconds: UInt64(after * 1e9))
        while let started, !started.value, Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        let t0 = ProcessInfo.processInfo.systemUptime
        task.cancel()
        let error = await task.value
        return (ProcessInfo.processInfo.systemUptime - t0, error)
    }

    static func isCancellation(_ error: Error?) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    @Test func stoppingCancelsARequestThatGetsNoAnswer() async throws {
        let server = try await MockServer([.init(silent: true)])
        defer { server.stop() }
        let client = Self.client(server)
        let r = await Self.cancel(after: 0.15) { _ = try await client.chat(messages: [], tools: []) }
        #expect(Self.isCancellation(r.error))
        #expect(r.seconds < 0.2)
    }

    @Test func stoppingCancelsAStreamMidReply() async throws {
        let server = try await MockServer([.init(chunks: Array(Self.streamed.prefix(1)), hang: true)])
        defer { server.stop() }
        let client = Self.client(server)
        let started = Box(false)
        let r = await Self.cancel(after: 0, when: started) {
            _ = try await client.chat(messages: [], tools: [], onText: { _ in started.value = true })
        }
        #expect(started.value)
        #expect(Self.isCancellation(r.error))
        #expect(r.seconds < 0.2)
    }

    @Test func stoppingCancelsTheRetryPause() async throws {
        let server = try await MockServer([.init(status: 503, contentType: "text/plain", headers: ["Retry-After": "9"], chunks: ["busy"])])
        defer { server.stop() }
        let client = Self.client(server)
        let waiting = Box(false)
        let r = await Self.cancel(after: 0, when: waiting) {
            _ = try await client.chat(messages: [], tools: [], onRetry: { _, _, _ in waiting.value = true })
        }
        #expect(Self.isCancellation(r.error))
        #expect(r.seconds < 0.2)
    }

    @Test func stoppingInterruptsLongTyping() async throws {
        let events = Box<[CGEvent]>([])
        let input = InputController(sink: { e in events.value.append(e) })
        let text = String(repeating: "很长的一段文字 ", count: 400)  // 3200 characters: about two seconds of typing
        let r = await Self.cancel(after: 0.1) { try input.type(text) }
        #expect(r.error is CancellationError)
        #expect(r.seconds < 0.2)
        let sent = events.value
        #expect(!sent.isEmpty && sent.count < 2 * 200)
        // Every key down got its key up: nothing is left held.
        #expect(sent.count % 2 == 0)
        for (i, e) in sent.enumerated() { #expect(e.type == (i % 2 == 0 ? .keyDown : .keyUp)) }
    }

    @Test func stoppingInterruptsManyBlankLines() async throws {
        let events = Box<[CGEvent]>([])
        let input = InputController(sink: { e in events.value.append(e) })
        let r = await Self.cancel(after: 0.1) { try input.type(String(repeating: "\n", count: 200)) }
        #expect(r.error is CancellationError)
        #expect(r.seconds < 0.2)
        #expect(events.value.count % 2 == 0 && events.value.last?.type == .keyUp)
    }

    @Test func stoppingInterruptsALongScroll() async throws {
        let events = Box<[CGEvent]>([])
        let input = InputController(sink: { e in events.value.append(e) })
        let r = await Self.cancel(after: 0.1) { try input.scroll(at: .zero, dx: 0, dy: -3, steps: 1000) }
        #expect(r.error is CancellationError)
        #expect(r.seconds < 0.2)
        #expect(events.value.count < 100)
    }

    @Test func stopLatencyIsMeasuredOnce() {
        let task = Task<Void, Never> { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        Stopper.shared.track(task)
        Stopper.shared.stop()
        let ms = Stopper.shared.takeStopLatency(now: ProcessInfo.processInfo.systemUptime + 0.05)
        #expect(ms.map { (45...200).contains($0) } == true)
        #expect(Stopper.shared.takeStopLatency() == nil)
        #expect(task.isCancelled)
    }
}
