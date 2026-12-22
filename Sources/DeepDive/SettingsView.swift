import SwiftUI

/// Model providers offered in the settings panel. Any OpenAI-compatible endpoint works through "custom".
struct Provider: Identifiable, Hashable {
    let id: String
    let name: String
    let baseURL: String
    let defaultModel: String
    let vision: Bool
    /// Where to create an API key.
    let keyPage: URL?
    /// A model server on this Mac: it needs no API key, and its model list is read when it is chosen.
    var local = false

    static let deepseek = Provider(
        id: "deepseek", name: L("DeepSeek (official)", "DeepSeek 官方"), baseURL: "https://api.deepseek.com", defaultModel: "deepseek-flash",
        vision: true, keyPage: URL(string: "https://platform.deepseek.com/api_keys"))
    static let nebius = Provider(
        id: "nebius", name: "Nebius Token Factory", baseURL: "https://api.tokenfactory.nebius.com/v1",
        defaultModel: "deepseek-ai/DeepSeek-V4.1-Flash-1017-fast", vision: true,
        keyPage: URL(string: "https://tokenfactory.nebius.com"))
    static let lmStudio = Provider(
        id: "lmstudio", name: L("LM Studio (this Mac)", "LM Studio（本机）"), baseURL: "http://localhost:1234/v1", defaultModel: "",
        vision: false, keyPage: nil, local: true)
    static let ollama = Provider(
        id: "ollama", name: L("Ollama (this Mac)", "Ollama（本机）"), baseURL: "http://localhost:11434/v1", defaultModel: "",
        vision: false, keyPage: nil, local: true)
    static let custom = Provider(
        id: "custom", name: L("Other (OpenAI-compatible)", "其他（兼容 OpenAI 接口）"), baseURL: "", defaultModel: "", vision: false, keyPage: nil)

    static let all = [deepseek, nebius, lmStudio, ollama, custom]

    /// Local servers accept any key; this one is stored so the configuration stays complete.
    static let localKey = "local"

    /// Chat models from a model list: embedding models cannot drive DeepDive.
    static func chatModels(_ ids: [String]) -> [String] {
        ids.filter { !$0.lowercased().contains("embed") }
    }

    static func matching(_ baseURL: String) -> Provider {
        let normalized = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return all.first { !$0.baseURL.isEmpty && $0.baseURL == normalized } ?? .custom
    }
}

/// Checks a key, address and model without running a task.
enum ConnectionTest {
    enum Result: Equatable {
        case ok(models: [String])
        /// The key works, but the model is not offered by this endpoint.
        case unknownModel(models: [String])
        case failed(String)
    }

    static func run(_ config: LLMConfig) async -> Result {
        let client = LLMClient(config: config)
        do {
            let models = try await client.listModels()
            if models.isEmpty || models.contains(config.model) { return .ok(models: models) }
            return .unknownModel(models: models)
        } catch let e as APIError where e.status == 404 || e.status == 405 {
            // Some endpoints have no model list: try a tiny chat request instead.
            do {
                _ = try await client.chat(messages: [["role": "user", "content": "Reply with OK."]], tools: [])
                return .ok(models: [])
            } catch {
                return .failed(explain(error))
            }
        } catch {
            return .failed(explain(error))
        }
    }

    /// Plain-language reasons for the usual failures.
    static func explain(_ error: Error) -> String {
        if let e = error as? APIError { return e.plain }
        if let e = error as? URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost: return L("No internet connection.", "没有网络连接。")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return L("Cannot connect to this API address. Check that it is correct.", "连不上这个接口地址，请检查地址是否写对。")
            case .timedOut: return L("The connection timed out. Try again later.", "连接超时，请稍后再试。")
            case .serverCertificateUntrusted, .secureConnectionFailed: return L("The secure connection failed (certificate problem).", "安全连接失败（证书问题）。")
            default: return e.localizedDescription
            }
        }
        return error.localizedDescription
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var provider = Provider.deepseek
    @State private var baseURL = ""
    @State private var modelID = ""
    @State private var key = ""
    @State private var vision = true
    @State private var models: [String] = []
    @State private var testing = false
    @State private var result: ConnectionTest.Result?
    @State private var saveError: String?
    /// True while `fill()` sets the fields, so the picker's onChange does not apply provider defaults.
    @State private var filling = false

    private var current: LLMConfig? { model.apiConfig }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Model and API", "模型与 API")).font(.title2.weight(.semibold))
                Text(L("DeepDive uses your own model service to understand the screen and decide what to do next. Fill in the fields below to get started.", "DeepDive 用你自己的模型服务来理解屏幕和决定下一步。填好下面几项就能用。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.bottom, 16)

            Form {
                Picker(L("Provider", "服务商"), selection: $provider) {
                    ForEach(Provider.all) { Text($0.name).tag($0) }
                }
                .onChange(of: provider) { _, new in
                    if !filling { providerChanged(new) }
                }

                if provider == .custom {
                    TextField(L("API address", "接口地址"), text: $baseURL, prompt: Text("https://example.com/v1"))
                } else {
                    LabeledContent(L("API address", "接口地址")) {
                        Text(provider.baseURL).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }

                if provider.local {
                    LabeledContent("API key") {
                        Text(L("Not needed for local models", "本机模型不需要")).foregroundStyle(.secondary)
                    }
                } else {
                VStack(alignment: .leading, spacing: 4) {
                    SecureField("API key", text: $key, prompt: Text(keyPrompt))
                    if let page = provider.keyPage {
                        Link(L("No key yet? Create one at \(provider.name) →", "还没有 key？去 \(provider.name) 创建 →"), destination: page).font(.caption)
                    }
                }
                }

                HStack {
                    TextField(L("Model", "模型"), text: $modelID, prompt: Text(L("Model name", "模型名称")))
                    if !models.isEmpty {
                        Menu {
                            ForEach(sortedModels, id: \.self) { id in
                                Button(id) { modelID = id }
                            }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help(L("Choose from this provider's models", "从这个服务商的模型列表里选"))
                    }
                }

                Toggle(L("Allow screenshots (if the model can read images)", "允许截图（模型能看图时）"), isOn: $vision)
                    .help(L("When on, the model can capture the current window if the text on screen is not enough. This also needs Screen Recording permission in System Settings.", "开启后，文字信息不够时模型可以截取当前窗口来看。还需要在系统设置里允许“屏幕录制”。"))
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .frame(height: provider == .custom ? 300 : 290)
            .padding(.horizontal, -20)

            status.frame(minHeight: 36, alignment: .topLeading)

            HStack {
                Button {
                    test()
                } label: {
                    if testing { ProgressView().controlSize(.small) } else { Text(L("Test Connection", "测试连接")) }
                }
                .disabled(testing || draft == nil)
                Spacer()
                Button(current == nil ? L("Later", "稍后再说") : L("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == nil || model.running)
            }
            if let note = sourceNote {
                Text(note).font(.caption).foregroundStyle(.secondary).padding(.top, 10)
            }
            if model.apiSource == .app {
                Button(L("Delete Saved Key and Settings", "删除保存的 key 和设置"), role: .destructive) {
                    model.clearAPISettings()
                    key = ""
                    fill()
                }
                .buttonStyle(.link)
                .font(.caption)
                .disabled(model.running)
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(width: 500)
        .onAppear(perform: fill)
    }

    // MARK: - State

    private var keyPrompt: String {
        if let k = reusableKey, k.count > 8 { return L("Saved (…\(k.suffix(4))); leave empty to keep it", "已保存（…\(k.suffix(4))），留空则不修改") }
        return L("Paste your API key", "粘贴你的 API key")
    }

    /// The key in use may be kept only for the same address: a key is never sent to another provider.
    private var reusableKey: String? {
        guard let current, let url = URL(string: effectiveBaseURL),
              Self.sameEndpoint(url, current.baseURL)
        else { return nil }
        return current.apiKey
    }

    static func sameEndpoint(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased() && a.port == b.port
    }

    private var effectiveBaseURL: String {
        (provider == .custom ? baseURL : provider.baseURL).trimmingCharacters(in: .whitespaces)
    }

    /// The configuration as entered; nil while something required is missing or invalid.
    private var draft: LLMConfig? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = provider.local ? Provider.localKey : (k.isEmpty ? (reusableKey ?? "") : k)
        let m = modelID.trimmingCharacters(in: .whitespaces)
        guard !apiKey.isEmpty, !m.isEmpty, LLMConfig.isAllowedBaseURL(effectiveBaseURL),
              let url = URL(string: effectiveBaseURL)
        else { return nil }
        return LLMConfig(apiKey: apiKey, baseURL: url, model: m, vision: vision)
    }

    private var sortedModels: [String] {
        // Models whose name mentions DeepSeek first: that is what DeepDive is tuned for.
        models.sorted { a, b in
            let da = a.lowercased().contains("deepseek"), db = b.lowercased().contains("deepseek")
            return da != db ? da : a < b
        }
    }

    private var sourceNote: String? {
        switch model.apiSource {
        case .environment: L("Note: settings from environment variables are in use. They take priority over what you save here.", "提示：当前用的是环境变量里的设置，它们优先于这里保存的设置。")
        case .file: L("Settings from the config file ~/.config/deepdive/config are in use. Once you save here, these settings are used instead and the key goes into the Keychain; you can then delete the key from the config file.", "当前用的是配置文件 ~/.config/deepdive/config 里的设置。在这里保存后，改用这里的设置，key 存进钥匙串；之后可以把配置文件里的 key 删掉。")
        case .app, nil: L("The API key is kept in the macOS Keychain and sent only to the API address above.", "API key 保存在 macOS 钥匙串里，只发给上面这个接口地址。")
        }
    }

    @ViewBuilder private var status: some View {
        if let saveError {
            Label(saveError, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
        } else if !effectiveBaseURL.isEmpty, !LLMConfig.isAllowedBaseURL(effectiveBaseURL) {
            Label(L("The API address must start with https:// (local models can use http://localhost)", "接口地址要以 https:// 开头（本机模型可以用 http://localhost）"), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        } else {
            switch result {
            case .ok(let list):
                Label(list.isEmpty ? L("Connected", "连接成功") : L("Connected, this model is available", "连接成功，这个模型可以用"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.callout)
            case .unknownModel:
                Label(L("The key works, but this provider has no model called “\(modelID)”. Use the button next to the model to choose one from the list.", "key 可以用，但这个服务商没有叫“\(modelID)”的模型。点模型右边的按钮从列表里选一个。"),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
            case .failed(let why):
                Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: - Actions

    private func fill() {
        filling = true
        if let c = current {
            provider = Provider.matching(c.baseURL.absoluteString)
            baseURL = c.baseURL.absoluteString
            modelID = c.model
            vision = c.vision
        } else {
            provider = .deepseek
            providerChanged(.deepseek)
        }
        // onChange runs after this update; clear the flag once it has.
        DispatchQueue.main.async { filling = false }
    }

    private func providerChanged(_ new: Provider) {
        result = nil
        models = []
        saveError = nil
        // Back to the provider in use: restore its settings. Otherwise start from the new provider's defaults.
        if let c = current, Provider.matching(c.baseURL.absoluteString) == new {
            baseURL = c.baseURL.absoluteString
            modelID = c.model
            vision = c.vision
        } else if new == .custom {
            baseURL = ""
            modelID = ""
            vision = new.vision
        } else {
            baseURL = new.baseURL
            modelID = new.defaultModel
            vision = new.vision
        }
        if new.local { loadLocalModels(new) }
    }

    /// Reads the model list of a server on this Mac, and picks its first chat model when none is set.
    private func loadLocalModels(_ local: Provider) {
        guard let url = URL(string: local.baseURL) else { return }
        let client = LLMClient(config: LLMConfig(apiKey: Provider.localKey, baseURL: url, model: "", vision: false))
        Task {
            do {
                let found = Provider.chatModels(try await client.listModels())
                guard provider == local else { return }
                models = found
                if modelID.isEmpty, let first = found.first { modelID = first }
                if found.isEmpty { result = .failed(L("No model is loaded in \(local.name). Download and load one that supports tool calling first.", "\(local.name) 里还没有加载模型。先在里面下载并加载一个支持工具调用的模型。")) }
            } catch {
                guard provider == local else { return }
                result = .failed(L("Cannot connect to \(local.name): open it and start its local server first (address \(local.baseURL)).", "连不上 \(local.name)：请先打开它并启动本机服务（地址 \(local.baseURL)）。"))
            }
        }
    }

    private func test() {
        guard let config = draft else { return }
        testing = true
        saveError = nil
        Task {
            let r = await ConnectionTest.run(config)
            testing = false
            result = r
            switch r {
            case .ok(let list), .unknownModel(let list): models = list
            case .failed: break
            }
        }
    }

    private func save() {
        guard let config = draft else { return }
        if let error = model.saveAPISettings(config) {
            saveError = error
        } else {
            dismiss()
        }
    }
}
