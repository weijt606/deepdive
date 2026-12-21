import Foundation
import Testing
@testable import deepdive

@Suite("Model and API settings")
struct APISettingsTests {
    let file = ["DEEPDIVE_API_KEY": "file-key", "DEEPDIVE_BASE_URL": "https://file.example/v1", "DEEPDIVE_MODEL": "file-model"]
    let saved = SavedAPISettings(baseURL: "https://app.example/v1", model: "app-model", vision: true)

    @Test func configFileAloneStillWorks() {
        let c = LLMConfig.resolve(file: file, env: [:], saved: nil, savedKey: nil)
        #expect(c?.apiKey == "file-key")
        #expect(c?.model == "file-model")
    }

    @Test func appSettingsReplaceTheFileAsAWhole() {
        let c = LLMConfig.resolve(file: file, env: [:], saved: saved, savedKey: "app-key")
        #expect(c == LLMConfig(apiKey: "app-key", baseURL: URL(string: "https://app.example/v1")!, model: "app-model", vision: true))
    }

    @Test func appSettingsWithoutAKeyDoNotBorrowTheFileKey() {
        // Never send one provider's key to another provider's address.
        #expect(LLMConfig.resolve(file: file, env: [:], saved: saved, savedKey: nil) == nil)
    }

    @Test func aKeyInTheEnvironmentMeansTheEnvironmentAsAWhole() {
        let env = ["DEEPDIVE_API_KEY": "env-key", "DEEPDIVE_BASE_URL": "https://env.example/v1"]
        let c = LLMConfig.resolve(file: file, env: env, saved: saved, savedKey: "app-key")
        #expect(c?.apiKey == "env-key")
        #expect(c?.baseURL.host == "env.example")
        // As before, the environment overrides the config file field by field.
        #expect(c?.model == "file-model")
    }

    @Test func environmentAddressNeverGetsTheSavedKey() {
        let c = LLMConfig.resolve(file: file, env: ["DEEPDIVE_BASE_URL": "https://env.example/v1"], saved: saved, savedKey: "app-key")
        #expect(c?.baseURL.host == "app.example")
        #expect(c?.apiKey == "app-key")
    }

    @Test func olderDeepSeekNamesStillWork() {
        let c = LLMConfig.resolve(file: ["DEEPSEEK_API_KEY": "old-key"], env: [:], saved: nil, savedKey: nil)
        #expect(c?.apiKey == "old-key")
        let both = LLMConfig.resolve(file: ["DEEPDIVE_API_KEY": "file-key"], env: ["DEEPSEEK_API_KEY": "env-key"], saved: saved, savedKey: "app-key")
        #expect(both?.apiKey == "env-key")
    }

    @Test func savedKeyIsKeptOnlyForTheSameAddress() {
        let a = URL(string: "https://api.deepseek.com")!
        #expect(SettingsView.sameEndpoint(a, URL(string: "HTTPS://API.deepseek.com")!))
        #expect(!SettingsView.sameEndpoint(a, URL(string: "https://api.tokenfactory.nebius.com/v1")!))
        #expect(!SettingsView.sameEndpoint(URL(string: "http://localhost:8080")!, URL(string: "http://localhost:9090")!))
    }

    @Test(arguments: ["https://api.deepseek.com", "https://x.example/v1", "http://localhost:11434/v1", "http://127.0.0.1:8080"])
    func allowedAddresses(_ url: String) {
        #expect(LLMConfig.isAllowedBaseURL(url))
    }

    @Test(arguments: ["", "api.deepseek.com", "http://api.example.com", "ftp://x.example", "https://"])
    func rejectedAddresses(_ url: String) {
        #expect(!LLMConfig.isAllowedBaseURL(url))
    }

    @Test func providerIsRecognizedFromItsAddress() {
        #expect(Provider.matching("https://api.deepseek.com/") == .deepseek)
        #expect(Provider.matching("https://api.tokenfactory.nebius.com/v1") == .nebius)
        #expect(Provider.matching("https://other.example/v1") == .custom)
        #expect(Provider.matching("http://localhost:1234/v1") == .lmStudio)
        #expect(Provider.matching("http://localhost:11434/v1/") == .ollama)
    }

    @Test func localServersNeedNoKeyAndAreAllowed() {
        for p in [Provider.lmStudio, .ollama] {
            #expect(p.local)
            #expect(p.keyPage == nil)
            #expect(LLMConfig.isAllowedBaseURL(p.baseURL))
        }
        #expect(!Provider.deepseek.local && !Provider.nebius.local && !Provider.custom.local)
    }

    @Test func embeddingModelsAreNotOffered() {
        #expect(Provider.chatModels(["qwen3.5-9b-mlx", "text-embedding-nomic-embed-text-v1.5", "nomic-embed-text:latest"])
            == ["qwen3.5-9b-mlx"])
    }

    @Test func failuresAreExplainedPlainly() {
        #expect(ConnectionTest.explain(APIError(status: 401, body: "")).contains("API key"))
        #expect(ConnectionTest.explain(APIError(status: 402, body: "")).contains(L("balance", "余额")))
        #expect(ConnectionTest.explain(URLError(.cannotFindHost)).contains(L("address", "地址")))
        // The raw response body (which may echo request details) is not shown in the friendly text.
        #expect(!ConnectionTest.explain(APIError(status: 500, body: "secret-ish details")).contains("secret-ish"))
        #expect(ConnectionTest.explain(APIError(status: 529, body: "worker overloaded")).contains(L("busy", "繁忙")))
    }

    @Test func busyServicesAreRetried() {
        for status in [429, 500, 502, 503, 504, 529] {
            #expect(APIError(status: status, body: "").isTransient)
        }
        for status in [400, 401, 402, 403, 404, 422] {
            #expect(!APIError(status: status, body: "").isTransient)
        }
    }

    @Test func retryWaitsFollowRetryAfterWithinLimits() {
        #expect(LLMClient.retryDelay(attempt: 0, retryAfter: nil) == LLMClient.retryDelays[0])
        #expect(LLMClient.retryDelay(attempt: 2, retryAfter: nil) == LLMClient.retryDelays[2])
        #expect(LLMClient.retryDelay(attempt: 9, retryAfter: nil) == LLMClient.retryDelays.last)
        #expect(LLMClient.retryDelay(attempt: 0, retryAfter: " 2 ") == 2)
        #expect(LLMClient.retryDelay(attempt: 0, retryAfter: "120") == 10)
        // An HTTP date or junk falls back to the fixed delay.
        #expect(LLMClient.retryDelay(attempt: 1, retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT") == LLMClient.retryDelays[1])
    }
}
