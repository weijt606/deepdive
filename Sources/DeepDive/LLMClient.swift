import Foundation

/// Settings for any OpenAI-compatible chat completions endpoint (DeepSeek, Nebius, ...).
struct LLMConfig: Equatable {
    var apiKey: String
    var baseURL: URL
    var model: String
    /// Whether the model accepts image input (enables the screenshot tool).
    var vision: Bool
    /// Whether replies are streamed (`DEEPDIVE_STREAM=0` turns it off).
    var stream: Bool = true

    /// Where the settings came from, shown in the settings panel.
    enum Source: Equatable { case app, file, environment }

    static func load() -> LLMConfig? {
        resolve(file: Config.fileValues(), env: Config.environmentValues(),
                saved: SavedAPISettings.load(), savedKey: SavedAPISettings.hasSaved ? Keychain.apiKey() : nil)
    }

    /// Each source is used as a whole, so a key is never paired with another source's address:
    /// an API key in the environment means the environment (over the config file, as before);
    /// otherwise the settings saved in the app; otherwise the config file (with environment overrides).
    static func resolve(file: [String: String], env: [String: String], saved: SavedAPISettings?, savedKey: String?) -> LLMConfig? {
        let file = normalized(file), env = normalized(env)
        if env["DEEPDIVE_API_KEY"] == nil, let saved {
            guard let savedKey, !savedKey.isEmpty else { return nil }
            var values = [
                "DEEPDIVE_API_KEY": savedKey, "DEEPDIVE_BASE_URL": saved.baseURL,
                "DEEPDIVE_MODEL": saved.model, "DEEPDIVE_VISION": saved.vision ? "1" : "0",
            ]
            // Streaming is a behaviour switch, not part of the key and address: it applies to every source.
            values["DEEPDIVE_STREAM"] = env["DEEPDIVE_STREAM"] ?? file["DEEPDIVE_STREAM"]
            return parse(values)
        }
        return parse(file.merging(env) { $1 })
    }

    static func source(env: [String: String] = Config.environmentValues()) -> Source? {
        if normalized(env)["DEEPDIVE_API_KEY"] != nil { return .environment }
        if SavedAPISettings.hasSaved { return .app }
        return normalized(Config.fileValues())["DEEPDIVE_API_KEY"] != nil ? .file : nil
    }

    /// The older DEEPSEEK_* names mean the same as DEEPDIVE_*; DEEPDIVE_* wins when both are set.
    static func normalized(_ values: [String: String]) -> [String: String] {
        var out = values
        for (k, v) in values where k.hasPrefix("DEEPSEEK_") {
            let name = "DEEPDIVE_" + k.dropFirst("DEEPSEEK_".count)
            if out[name] == nil { out[name] = v }
            out[k] = nil
        }
        return out
    }

    static func parse(_ values: [String: String]) -> LLMConfig? {
        guard let key = values["DEEPDIVE_API_KEY"] ?? values["DEEPSEEK_API_KEY"], !key.isEmpty else { return nil }
        let base = values["DEEPDIVE_BASE_URL"] ?? values["DEEPSEEK_BASE_URL"] ?? "https://api.deepseek.com"
        let model = values["DEEPDIVE_MODEL"] ?? values["DEEPSEEK_MODEL"] ?? "deepseek-flash"
        guard let url = URL(string: base) else { return nil }
        let vision: Bool
        if let v = values["DEEPDIVE_VISION"] {
            vision = ["1", "true", "yes", "on"].contains(v.lowercased())
        } else {
            // DeepSeek's own API accepts images on its Flash model; other hosts are assumed text-only.
            vision = (url.host ?? "").hasSuffix("deepseek.com")
        }
        let stream = values["DEEPDIVE_STREAM"].map { !["0", "false", "no", "off"].contains($0.lowercased()) } ?? true
        return LLMConfig(apiKey: key, baseURL: url, model: model, vision: vision, stream: stream)
    }

    /// Only https, except for a model running on this Mac (http://localhost).
    static func isAllowedBaseURL(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let host = url.host, !host.isEmpty,
              let scheme = url.scheme?.lowercased()
        else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
    }
}

/// Model settings saved from the app's settings panel. The API key itself is kept in the Keychain.
struct SavedAPISettings: Equatable {
    var baseURL: String
    var model: String
    var vision: Bool

    private static let defaults = UserDefaults.standard
    private static let baseKey = "apiBaseURL", modelKey = "apiModel", visionKey = "apiVision"

    static var hasSaved: Bool { defaults.string(forKey: baseKey) != nil }

    static func load() -> SavedAPISettings? {
        guard let base = defaults.string(forKey: baseKey), let model = defaults.string(forKey: modelKey) else { return nil }
        return SavedAPISettings(baseURL: base, model: model, vision: defaults.bool(forKey: visionKey))
    }

    func save() {
        Self.defaults.set(baseURL, forKey: Self.baseKey)
        Self.defaults.set(model, forKey: Self.modelKey)
        Self.defaults.set(vision, forKey: Self.visionKey)
    }

    static func remove() {
        for key in [baseKey, modelKey, visionKey] { defaults.removeObject(forKey: key) }
        Keychain.deleteAPIKey()
    }
}

/// The API key in the login Keychain, readable only by DeepDive (and by you, in Keychain Access).
enum Keychain {
    private static let service = "local.deepdive.DeepDive"
    private static let account = "api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func apiKey() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setAPIKey(_ key: String) -> Bool {
        let data = Data(key.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "DeepDive API key"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func deleteAPIKey() {
        SecItemDelete(query as CFDictionary)
    }
}

enum Config {
    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/deepdive/config")

    /// Reads ~/.config/deepdive/config (KEY=VALUE lines), then lets DEEPDIVE_* / DEEPSEEK_* environment variables override it.
    static func values() -> [String: String] {
        fileValues().merging(environmentValues()) { $1 }
    }

    static func fileValues() -> [String: String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        return parse(text)
    }

    /// Parses KEY=VALUE lines: `#` comments and blank lines are skipped, an `export` prefix is allowed,
    /// matching surrounding quotes are removed, and empty values are left out.
    static func parse(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            var key = line[..<eq].trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("export"), let next = key.dropFirst(6).first, next.isWhitespace {
                key = key.dropFirst(6).trimmingCharacters(in: .whitespaces)
            }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, f == "\"" || f == "'", value.last == f {
                value = String(value.dropFirst().dropLast())
            }
            if !value.isEmpty { values[key] = value }
        }
        return values
    }

    static func environmentValues() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { (k, v) in
            (k.hasPrefix("DEEPDIVE_") || k.hasPrefix("DEEPSEEK_")) && !v.isEmpty
        }
    }
}

struct InsecureAddress: LocalizedError {
    var errorDescription: String? { L("The API address must start with https:// (except http://localhost on this Mac). The API key was not sent.", "接口地址必须以 https:// 开头（只有本机的 http://localhost 例外），API key 没有发出。") }
}

struct APIError: LocalizedError {
    let status: Int
    let body: String

    /// Busy or briefly unavailable: worth trying again after a pause.
    var isTransient: Bool { [429, 500, 502, 503, 504, 529].contains(status) }

    /// A plain-language reason, without the response body.
    var plain: String {
        switch status {
        case 401, 403: return L("The API key is wrong or has no access (\(status)). Check that you copied the whole key.", "API key 不对，或者没有权限（\(status)）。请检查 key 是否复制完整。")
        case 402: return L("Your account balance is too low (402).", "账户余额不足（402）。")
        case 404: return L("The API address or model name is wrong (404).", "接口地址或模型名不对（404）。")
        case 429: return L("Too many requests, or your quota is used up (429). Try again later.", "请求太频繁或额度用完了（429），稍后再试。")
        case 300...399: return L("The API redirected to another address (\(status)). DeepDive did not follow it, to protect your API key. Enter the final API address.", "接口把请求转到了另一个地址（\(status)），为了保护 API key 没有跟过去。请填写最终的接口地址。")
        case 500, 502, 503, 504, 529: return L("The model service is busy or unavailable right now (\(status)). Try again later or use another provider.", "模型服务暂时繁忙或不可用（\(status)），稍后再试，或换一个服务商。")
        default: return L("The API returned error \(status).", "接口返回错误 \(status)。")
        }
    }

    var errorDescription: String? { "\(plain)\(Self.rawReplyMark)\(body.prefix(300))" }

    /// Stands before the provider's raw reply. The log file keeps only what comes before it (see LogPrivacy).
    static let rawReplyMark = "\n" + L("Raw reply: ", "接口原文：")
}

/// Follows a redirect only to the same scheme, host and port, so the Authorization header never
/// goes to another server. Otherwise the redirect response itself is returned and reported.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    static func allows(from original: URL?, to target: URL?) -> Bool {
        guard let a = original, let b = target else { return false }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && a.port == b.port
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allows(from: task.originalRequest?.url, to: request.url) ? request : nil)
    }
}

final class LLMClient {
    let config: LLMConfig
    private let session: URLSession
    /// Counts calls and tokens (benchmark only).
    var meter: UsageMeter?

    init(config: LLMConfig) {
        self.config = config
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        // Nothing about these requests needs to outlive them: no cookies, no cache on disk.
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        session = URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
    }

    /// Refuses to send the key anywhere but https (or http to this Mac), whichever source the address came from.
    private func checkAddress() throws {
        guard LLMConfig.isAllowedBaseURL(config.baseURL.absoluteString) else {
            throw InsecureAddress()
        }
    }

    /// Lists model ids from GET /models.
    func listModels() async throws -> [String] {
        try checkAddress()
        var req = URLRequest(url: config.baseURL.appendingPathComponent("models"))
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, body: String(decoding: data, as: UTF8.self))
        }
        let json = try JSONDecoder().decode(JSON.self, from: data)
        return (json["data"]?.array ?? []).compactMap { $0["id"]?.string }.sorted()
    }

    /// Pauses before each retry of a busy or briefly unavailable service.
    static let retryDelays: [TimeInterval] = [1, 3, 6]

    /// How long to wait before retry number `attempt` (from 0): the server's Retry-After when it gives
    /// a short one, otherwise the fixed delay.
    static func retryDelay(attempt: Int, retryAfter: String?) -> TimeInterval {
        let fixed = retryDelays[min(attempt, retryDelays.count - 1)]
        guard let value = retryAfter.flatMap({ TimeInterval($0.trimmingCharacters(in: .whitespaces)) }), value >= 0 else { return fixed }
        return min(value, 10)
    }

    /// Sends one chat completion request and returns the assistant message object. A busy or briefly
    /// unavailable service (429, 5xx, 529) or a dropped connection is retried a few times;
    /// `onRetry` hears about each retry before its pause.
    ///
    /// The reply is streamed unless `DEEPDIVE_STREAM=0` or the provider does not support it; `onText`
    /// then receives the reply text received so far (the whole text each time, not only the new piece),
    /// as it arrives. Reasoning (`reasoning_content`) is never passed to it. Cancelling the calling task
    /// cancels the request, a retry's pause and the stream.
    func chat(messages: [JSON], tools: [JSON],
              onRetry: ((_ reason: String, _ attempt: Int, _ delay: TimeInterval) -> Void)? = nil,
              onText: ((String) -> Void)? = nil) async throws -> JSON {
        var attempt = 0
        while true {
            do {
                let reply = try await chatOnce(messages: messages, tools: tools, onText: onText)
                meter?.record(reply: reply)  // streamed or not
                return reply
            } catch {
                if Task.isCancelled { throw CancellationError() }
                let retryable: (reason: String, retryAfter: String?)?
                if let e = error as? RetryableAPIError {
                    retryable = ("\(e.error.status)", e.retryAfter)
                } else if let e = error as? URLError, e.code == .networkConnectionLost {
                    retryable = (L("connection lost", "连接中断"), nil)
                } else {
                    retryable = nil
                }
                guard let retryable, attempt < Self.retryDelays.count else {
                    throw (error as? RetryableAPIError)?.error ?? error
                }
                let delay = Self.retryDelay(attempt: attempt, retryAfter: retryable.retryAfter)
                attempt += 1
                onRetry?(retryable.reason, attempt, delay)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    /// An APIError worth retrying, with the server's Retry-After header.
    private struct RetryableAPIError: Error {
        let error: APIError
        let retryAfter: String?
    }

    /// Set once the provider refused a streamed request; later requests on this client don't stream.
    private let streamRefused = LockedFlag()

    /// Error bodies are read up to this size.
    static let maxErrorBody = 64 * 1024

    /// Whether a 400 reply says the provider does not accept the `stream` parameter.
    static func refusesStreaming(status: Int, body: String) -> Bool {
        status == 400 && body.lowercased().contains("stream")
    }

    private func chatOnce(messages: [JSON], tools: [JSON], onText: ((String) -> Void)?) async throws -> JSON {
        let stream = config.stream && !streamRefused.isSet
        do {
            return try await send(messages: messages, tools: tools, stream: stream, onText: onText)
        } catch let e as APIError where stream && Self.refusesStreaming(status: e.status, body: e.body) {
            // This provider doesn't support streaming: ask again the plain way, and from now on.
            streamRefused.set()
            return try await send(messages: messages, tools: tools, stream: false, onText: nil)
        }
    }

    private func send(messages: [JSON], tools: [JSON], stream: Bool, onText: ((String) -> Void)?) async throws -> JSON {
        try checkAddress()
        var req = URLRequest(url: config.baseURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream { req.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept") }
        var body: [String: JSON] = [
            "model": .string(config.model),
            "messages": .array(messages),
            "stream": .bool(stream),
            "temperature": .number(0.2),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools)
            body["tool_choice"] = "auto"
        }
        req.httpBody = try JSONEncoder().encode(JSON.object(body))

        let (bytes, response) = try await session.bytes(for: req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let data = try await Self.collect(bytes, limit: Self.maxErrorBody)
            let error = APIError(status: status, body: String(decoding: data, as: UTF8.self))
            if error.isTransient {
                throw RetryableAPIError(error: error, retryAfter: http?.value(forHTTPHeaderField: "Retry-After"))
            }
            throw error
        }
        let contentType = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard stream, contentType.contains("text/event-stream") else {
            // Not streamed (or the provider answered with plain JSON anyway): one JSON document.
            let data = try await Self.collect(bytes, limit: ChatStreamParser.maxTotalBytes + 1)
            guard data.count <= ChatStreamParser.maxTotalBytes else {
                throw APIError(status: status, body: L("The reply is larger than \(ChatStreamParser.maxTotalBytes >> 20) MB and was dropped.", "回复超过 \(ChatStreamParser.maxTotalBytes >> 20) MB，已放弃。"))
            }
            return try Self.decodeMessage(data, status: status)
        }

        var parser = ChatStreamParser()
        var line: [UInt8] = []
        var shown = ""
        do {
            for try await byte in bytes {
                line.append(byte)
                // A line that never ends is handed over in pieces; the parser enforces the limits.
                if line.count >= 64 << 10, byte != 0x0A {
                    try parser.feed(line)
                    line.removeAll(keepingCapacity: true)
                    continue
                }
                // Hand over whole lines, so events are parsed as soon as they are complete.
                guard byte == 0x0A else { continue }
                try Task.checkCancellation()
                try parser.feed(line)
                line.removeAll(keepingCapacity: true)
                if let onText, parser.content != shown {
                    shown = parser.content
                    onText(shown)
                }
            }
            try parser.feed(line)
            return try parser.finish()
        } catch let e as APIError where e.isTransient && !parser.receivedAny {
            // The service reported "busy" before any of the reply arrived: same as a busy status code.
            throw RetryableAPIError(error: e, retryAfter: nil)
        } catch let e as URLError where e.code != .cancelled && parser.receivedAny && !Task.isCancelled {
            // The connection broke after part of the reply arrived: say so plainly instead of a network code.
            throw ChatStreamParser.Failure.incomplete
        }
    }

    /// Reads a response body, at most `limit` bytes if given.
    private static func collect(_ bytes: URLSession.AsyncBytes, limit: Int?) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if let limit, data.count >= limit { break }
        }
        return data
    }

    static func decodeMessage(_ data: Data, status: Int) throws -> JSON {
        let json = try JSONDecoder().decode(JSON.self, from: data)
        guard let message = json["choices"]?.array?.first?["message"] else {
            throw APIError(status: status, body: L("The response has no choices[0].message: \(String(decoding: data, as: UTF8.self).prefix(300))", "响应里没有 choices[0].message：\(String(decoding: data, as: UTF8.self).prefix(300))"))
        }
        // Token counts ride along on the message; the agent reads them and never sends them back.
        if let usage = json["usage"], var o = message.object {
            o["usage"] = usage
            return .object(o)
        }
        return message
    }
}
