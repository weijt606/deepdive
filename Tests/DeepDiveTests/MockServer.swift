import Foundation
import Network

/// A tiny HTTP server on 127.0.0.1 for testing LLMClient end to end. Each request gets the next response
/// in the list (the last one repeats). Plain http to this Mac is the one address the client allows besides https.
final class MockServer: @unchecked Sendable {
    struct Response {
        var status = 200
        var contentType = "text/event-stream"
        var headers: [String: String] = [:]
        /// Body pieces, sent one after another with `delay` between them.
        var chunks: [String] = []
        var delay: TimeInterval = 0
        /// Keep the connection open after the last piece (a stream that stalls).
        var hang = false
        /// Never answer at all.
        var silent = false
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "mock-server")
    private let lock = NSLock()
    private var responses: [Response]
    private var served = 0
    private var _requests: [String] = []
    private var connections: [NWConnection] = []
    private(set) var port: UInt16 = 0

    /// The raw requests received (head and body).
    var requests: [String] { lock.lock(); defer { lock.unlock() }; return _requests }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }

    init(_ responses: [Response]) async throws {
        self.responses = responses
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            self.lock.lock(); self.connections.append(conn); self.lock.unlock()
            conn.start(queue: self.queue)
            self.receive(conn, buffer: Data())
        }
        let started = Once()
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed, .cancelled: if started.first() { c.resume() }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        port = listener.port?.rawValue ?? 0
    }

    func stop() {
        listener.cancel()
        lock.lock(); let all = connections; connections = []; lock.unlock()
        all.forEach { $0.cancel() }
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.completeRequest(buffer) {
                self.answer(conn, request: request)
            } else if !complete, error == nil {
                self.receive(conn, buffer: buffer)
            }
        }
    }

    /// The request once its head and its Content-Length body have arrived.
    private static func completeRequest(_ data: Data) -> String? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        let length = head.split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        guard data.count - end.upperBound >= length else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func answer(_ conn: NWConnection, request: String) {
        lock.lock()
        _requests.append(request)
        let r = responses[min(served, responses.count - 1)]
        served += 1
        lock.unlock()
        if r.silent { return }
        var head = "HTTP/1.1 \(r.status) Mock\r\nContent-Type: \(r.contentType)\r\nConnection: close\r\n"
        for (k, v) in r.headers { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        for (i, chunk) in r.chunks.enumerated() {
            queue.asyncAfter(deadline: .now() + r.delay * Double(i + 1)) {
                conn.send(content: Data(chunk.utf8), completion: .contentProcessed { _ in })
            }
        }
        guard !r.hang else { return }
        queue.asyncAfter(deadline: .now() + r.delay * Double(r.chunks.count + 1) + 0.01) {
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; let was = done; done = true; return !was }
    }
}

/// A value shared between a test and a callback on another thread.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
