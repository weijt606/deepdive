import Foundation

/// Settings for any OpenAI-compatible chat completions endpoint (DeepSeek, Nebius, ...).
struct LLMConfig {
    var apiKey: String
    var baseURL: URL
    var model: String
    /// Whether the model accepts image input (enables the screenshot tool).
    var vision: Bool

    static func load() -> LLMConfig? {
        let values = Config.values()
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
        return LLMConfig(apiKey: key, baseURL: url, model: model, vision: vision)
    }
}

enum Config {
    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/deepdive/config")

    /// Reads ~/.config/deepdive/config (KEY=VALUE lines), then lets DEEPDIVE_* / DEEPSEEK_* environment variables override it.
    static func values() -> [String: String] {
        var values: [String: String] = [:]
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "export ", with: "")
                var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, let f = value.first, f == "\"" || f == "'", value.last == f {
                    value = String(value.dropFirst().dropLast())
                }
                if !value.isEmpty { values[key] = value }
            }
        }
        for (k, v) in ProcessInfo.processInfo.environment
        where (k.hasPrefix("DEEPDIVE_") || k.hasPrefix("DEEPSEEK_")) && !v.isEmpty {
            values[k] = v
        }
        return values
    }
}

struct APIError: LocalizedError {
    let status: Int
    let body: String
    var errorDescription: String? { "模型接口返回错误 \(status)：\(body.prefix(600))" }
}

final class LLMClient {
    let config: LLMConfig
    private let session: URLSession

    init(config: LLMConfig) {
        self.config = config
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120
        session = URLSession(configuration: c)
    }

    /// Lists model ids from GET /models.
    func listModels() async throws -> [String] {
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

    /// Sends one chat completion request and returns the assistant message object.
    func chat(messages: [JSON], tools: [JSON]) async throws -> JSON {
        var req = URLRequest(url: config.baseURL.appendingPathComponent("chat/completions"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: JSON] = [
            "model": .string(config.model),
            "messages": .array(messages),
            "stream": false,
            "temperature": .number(0.2),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools)
            body["tool_choice"] = "auto"
        }
        req.httpBody = try JSONEncoder().encode(JSON.object(body))

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw APIError(status: status, body: String(decoding: data, as: UTF8.self))
        }
        let json = try JSONDecoder().decode(JSON.self, from: data)
        guard let message = json["choices"]?.array?.first?["message"] else {
            throw APIError(status: status, body: "响应里没有 choices[0].message：\(String(decoding: data, as: UTF8.self).prefix(300))")
        }
        return message
    }
}
