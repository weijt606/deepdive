import Foundation

/// Assembles a streamed chat completion (server-sent events from an OpenAI-compatible API) into the same
/// assistant message object the non-streaming API returns, so the rest of the agent does not change.
///
/// Feed it the response bytes in whatever pieces the network delivers, then call `finish()`.
/// It handles `data:` lines, `data: [DONE]`, comments and keep-alives (lines starting with `:`), CRLF and
/// lone CR line ends, events split across chunks, text deltas, DeepSeek's `reasoning_content` (kept for the
/// conversation, never shown as reply text) and tool calls whose arguments arrive in pieces keyed by `index`.
struct ChatStreamParser {
    /// The stream broke off or reported an error.
    enum Failure: LocalizedError, Equatable {
        /// The connection closed before the reply was complete, after part of it had arrived.
        case incomplete
        /// The service reported an error in the middle of the stream.
        case server(String)
        /// An event was not valid JSON.
        case malformed(String)

        var errorDescription: String? {
            switch self {
            case .incomplete: L("The model's reply broke off (no end marker received). This step was not carried out. Please try again.", "模型的回复在中途断开了（没有收到结束标记），这一步没有执行。请重试。")
            case .server(let message): L("The model service reported an error during its reply: \(message.prefix(300))", "模型服务在回复途中报错：\(message.prefix(300))")
            case .malformed(let text): L("The model service returned streaming data that cannot be parsed: \(text.prefix(200))", "模型服务返回了无法解析的流式数据：\(text.prefix(200))")
            }
        }
    }

    private struct ToolCall {
        var id = ""
        var type = ""
        var name = ""
        var arguments = ""
    }

    /// Limits against a broken or hostile server: one line, one event's data lines, the whole reply.
    static let maxLineBytes = 1 << 20
    static let maxPendingLines = 64
    static let maxTotalBytes = 16 << 20
    private var totalBytes = 0

    /// Bytes of a line that has not ended yet.
    private var line: [UInt8] = []
    /// The previous byte was a CR, so a following LF belongs to the same line end.
    private var afterCR = false
    /// `data:` lines of the current event that did not parse on their own yet.
    private var pending: [String] = []

    private(set) var content = ""
    private(set) var usage: JSON?
    private(set) var reasoning = ""
    private var calls: [Int: ToolCall] = [:]
    private(set) var finishReason: String?
    /// `data: [DONE]` arrived.
    private(set) var done = false
    /// Any event with a choice arrived (text, reasoning, a tool call or a finish reason).
    private(set) var receivedAny = false

    /// Whether the stream ended properly: `[DONE]` or a finish reason.
    var isComplete: Bool { done || finishReason != nil }

    /// Feeds the next piece of the response.
    mutating func feed<S: Sequence>(_ bytes: S) throws where S.Element == UInt8 {
        for b in bytes {
            totalBytes += 1
            if totalBytes > Self.maxTotalBytes { throw Failure.malformed(L("reply larger than \(Self.maxTotalBytes >> 20) MB", "回复超过 \(Self.maxTotalBytes >> 20) MB")) }
            if afterCR {
                afterCR = false
                if b == 0x0A { continue }
            }
            if b == 0x0A || b == 0x0D {
                afterCR = b == 0x0D
                let text = String(decoding: line, as: UTF8.self)
                line.removeAll(keepingCapacity: true)
                try handleLine(text)
            } else {
                line.append(b)
                if line.count > Self.maxLineBytes { throw Failure.malformed(L("line longer than \(Self.maxLineBytes >> 20) MB", "一行超过 \(Self.maxLineBytes >> 20) MB")) }
            }
        }
    }

    /// Ends the stream: handles a last line without a line end and any event still waiting, then
    /// returns the assembled message. Throws when the stream broke off: a `URLError(.networkConnectionLost)`
    /// (retryable) if nothing had arrived yet, `Failure.incomplete` otherwise.
    mutating func finish() throws -> JSON {
        if !line.isEmpty {
            let text = String(decoding: line, as: UTF8.self)
            line.removeAll()
            try handleLine(text)
        }
        try dispatchPending()
        guard isComplete else {
            if !receivedAny { throw URLError(.networkConnectionLost) }
            throw Failure.incomplete
        }
        return message
    }

    /// The message in the shape of `choices[0].message` of a non-streaming reply.
    var message: JSON {
        var o: [String: JSON] = ["role": "assistant", "content": .string(content)]
        // Rides along like in a plain reply; the agent reads it and never sends it back.
        if let usage { o["usage"] = usage }
        if !reasoning.isEmpty { o["reasoning_content"] = .string(reasoning) }
        if !calls.isEmpty {
            o["tool_calls"] = .array(calls.keys.sorted().map { index in
                let c = calls[index]!
                return [
                    // A tool result must name its call; providers that leave the id out get a stable one.
                    "id": .string(c.id.isEmpty ? "call_\(index)" : c.id),
                    "type": .string(c.type.isEmpty ? "function" : c.type),
                    "function": ["name": .string(c.name), "arguments": .string(c.arguments)],
                ]
            })
        }
        return .object(o)
    }

    // MARK: - Lines and events

    private mutating func handleLine(_ text: String) throws {
        if text.isEmpty {
            // A blank line ends an event.
            try dispatchPending()
            return
        }
        if text.hasPrefix(":") { return }  // comment or keep-alive
        let field: Substring, value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            var v = text[text.index(after: colon)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(text)
            value = ""
        }
        guard field == "data" else { return }  // event:, id:, retry: carry nothing we need
        pending.append(String(value))
        if pending.count > Self.maxPendingLines { throw Failure.malformed(L("too many data lines in one event", "一个事件的 data 行太多")) }
        // Most servers send one JSON object per line; handle it right away, so a server that leaves out
        // the blank line between events still works. A JSON object spread over several data lines
        // waits for the blank line.
        let joined = pending.joined(separator: "\n")
        if joined == "[DONE]" || JSON.parse(joined)?.object != nil {
            pending.removeAll()
            try handleEvent(joined)
        }
    }

    private mutating func dispatchPending() throws {
        guard !pending.isEmpty else { return }
        let joined = pending.joined(separator: "\n")
        pending.removeAll()
        try handleEvent(joined)
    }

    private mutating func handleEvent(_ data: String) throws {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || done { return }
        if trimmed == "[DONE]" {
            done = true
            return
        }
        guard let json = JSON.parse(trimmed), json.object != nil else { throw Failure.malformed(trimmed) }
        if let error = json["error"], error != .null {
            throw Self.serverFailure(error)
        }
        // Token counts, when the provider sends them (often in a last event without choices).
        if let u = json["usage"], u.object != nil { usage = u }
        guard let choice = json["choices"]?.array?.first else { return }  // e.g. a usage-only event
        receivedAny = true
        if let reason = choice["finish_reason"]?.string, !reason.isEmpty { finishReason = reason }
        guard let delta = choice["delta"] ?? choice["message"] else { return }
        if let text = delta["content"]?.string { content += text }
        if let text = delta["reasoning_content"]?.string { reasoning += text }
        for (position, piece) in (delta["tool_calls"]?.array ?? []).enumerated() {
            let index = piece["index"]?.int ?? position
            var call = calls[index] ?? ToolCall()
            if let id = piece["id"]?.string, !id.isEmpty, call.id.isEmpty { call.id = id }
            if let type = piece["type"]?.string, !type.isEmpty, call.type.isEmpty { call.type = type }
            if let name = piece["function"]?["name"]?.string, !name.isEmpty, name != call.name { call.name += name }
            if let args = piece["function"]?["arguments"]?.string { call.arguments += args }
            calls[index] = call
        }
    }

    /// `{"error": {"message": ..., "code": ...}}` or `{"error": "..."}` in the middle of a stream.
    static func serverFailure(_ error: JSON) -> Error {
        let message = error["message"]?.string ?? error.string ?? "\(error)"
        if let code = error["code"]?.int ?? error["status"]?.int, (400..<600).contains(code) {
            return APIError(status: code, body: message)
        }
        return Failure.server(message)
    }
}

/// The part of a reply that is still being written which may be shown as the model's current thought:
/// complete `<think>…</think>` blocks and an unfinished `<think>` at the end are left out, like `Agent.stripThinking`.
enum LiveThought {
    static func visible(_ partial: String) -> String {
        var s = Agent.stripThinking(partial)
        if let open = s.range(of: "<think>", options: .backwards) { s = String(s[..<open.lowerBound]) }
        // A tag that is still arriving ("<thi") is not shown either.
        if let lt = s.lastIndex(of: "<"), "<think>".hasPrefix(s[lt...]) { s = String(s[..<lt]) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
