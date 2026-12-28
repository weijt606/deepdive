import AppKit
import Speech
import SwiftUI

// The GUI app is the only part that operates the Mac; it must be started with `open DeepDive.app`
// so macOS grants Accessibility to DeepDive itself rather than to the terminal that launched it.
// From a terminal, only the diagnostics below run; they need no special permissions.

let arguments = Array(CommandLine.arguments.dropFirst())

func usage() {
    print(L("""
    DeepDive \(DeepDive.version) — operate your Mac with DeepSeek

    Start the app:  open DeepDive.app        (enter tasks in its window)

    Diagnostic commands (no system permissions needed):
      deepdive --check            test the model API and tool calling
      deepdive --models [filter]  list the models the API offers
      deepdive --policy           show the blocklist
      deepdive --voice            show voice settings and the on-device speech model

    Config file: \(Config.file.path)
    """, """
    DeepDive \(DeepDive.version) — 用 DeepSeek 操作你的 Mac

    启动应用：  open DeepDive.app        （在窗口里输入任务）

    终端诊断命令（不需要任何系统权限）：
      deepdive --check            测试模型接口和工具调用
      deepdive --models [关键词]   列出接口上可用的模型
      deepdive --policy           查看黑名单
      deepdive --voice            查看语音设置和本机识别模型

    配置文件：\(Config.file.path)
    """))
}

func runDiagnostics(_ body: @escaping () async -> Int32) -> Never {
    setvbuf(stdout, nil, _IONBF, 0)
    Task { exit(await body()) }
    RunLoop.main.run()
    exit(0)
}

func loadClient() -> LLMClient? {
    guard let config = LLMConfig.load() else {
        UI.error(L("No API key found. Enter it under “Model and API Settings” in the DeepDive window, or set DEEPDIVE_API_KEY in \(Config.file.path).", "没有找到 API key。请在 DeepDive 窗口的“模型与 API 设置”里填写，或在 \(Config.file.path) 里填写 DEEPDIVE_API_KEY。"))
        return nil
    }
    return LLMClient(config: config)
}

switch arguments.first {
case "-h", "--help":
    usage()

case "-v", "--version":
    print("DeepDive \(DeepDive.version)")

case "--models":
    guard let client = loadClient() else { exit(1) }
    runDiagnostics {
        do {
            let filter = arguments.dropFirst().first?.lowercased()
            let ids = try await client.listModels().filter { filter == nil || $0.lowercased().contains(filter!) }
            print(ids.isEmpty ? L("(No matching models)", "（没有匹配的模型）") : ids.joined(separator: "\n"))
            return 0
        } catch {
            UI.error(error.localizedDescription)
            return 1
        }
    }

case "--check":
    guard let client = loadClient() else { exit(1) }
    runDiagnostics {
        let config = client.config
        UI.info(L("API: \(config.baseURL.absoluteString)  Model: \(config.model)  Screenshots: \(config.vision ? "on" : "off")", "接口：\(config.baseURL.absoluteString)  模型：\(config.model)  截图：\(config.vision ? "开" : "关")"))
        let tools: [JSON] = [
            ["type": "function", "function": [
                "name": "finish", "description": "Report the result.",
                "parameters": ["type": "object", "properties": ["summary": ["type": "string"]], "required": ["summary"]],
            ]],
        ]
        let start = Date()
        do {
            let reply = try await client.chat(
                messages: [["role": "user", "content": "Call the finish tool with summary 'ok'."]], tools: tools)
            let call = reply["tool_calls"]?.array?.first?["function"]
            let seconds = Date().timeIntervalSince(start)
            if let name = call?["name"]?.string {
                UI.success(String(format: L("Tool calling works: %@ %@, took %.1fs", "工具调用正常：%@ %@，用时 %.1fs"), name, call?["arguments"]?.string ?? "", seconds))
                return 0
            }
            UI.warn(L("The model replied but did not call the tool (it may not support tool calling): \(reply["content"]?.string ?? "")", "模型回复了，但没有调用工具（这个模型可能不支持 tool calling）：\(reply["content"]?.string ?? "")"))
            return 2
        } catch {
            UI.error(error.localizedDescription)
            return 1
        }
    }

case "--policy":
    let p = Policy.load()
    print(L("Blocked apps (bundle id):\n  ", "屏蔽的应用（bundle id）：\n  ") + p.blockedBundleIDs.sorted().joined(separator: "\n  "))
    print(L("Blocked bundle id prefixes: ", "屏蔽的 bundle id 前缀：") + p.blockedBundlePrefixes.joined(separator: ", "))
    print(L("Blocked websites:\n  ", "屏蔽的网站：\n  ") + p.blockedDomains.joined(separator: "\n  "))
    print(L("\nChange these with DEEPDIVE_BLOCK_APPS / DEEPDIVE_ALLOW_APPS / DEEPDIVE_BLOCK_DOMAINS (comma-separated) in the config file.", "\n在配置文件里用 DEEPDIVE_BLOCK_APPS / DEEPDIVE_ALLOW_APPS / DEEPDIVE_BLOCK_DOMAINS（逗号分隔）调整。"))

case "--voice":
    let v = VoiceSettings.load()
    print(L("Voice: \(v.enabled ? "on" : "off")  Speech language: \(v.language)  Hold-to-talk key: \(v.talkKey.rawValue)  Spoken replies: \(v.speak.rawValue)", "语音：\(v.enabled ? "开" : "关")  识别语言：\(v.language)  按住说话键：\(v.talkKey.rawValue)  语音播报：\(v.speak.rawValue)"))
    if v.enabled {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: v.language))
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var model = SpeechModels.State.unavailable
        Task.detached {
            model = await SpeechModels.currentState(v.language)
            answer.signal()
        }
        answer.wait()
        let availability = SpeechInput.availability(dictation: recognizer?.supportsOnDeviceRecognition, model: model)
        if availability == .unsupported {
            UI.error(L("macOS has no speech recognition for \(v.language).", "系统不支持 \(v.language) 的语音识别。"))
            exit(1)
        } else if availability == .ready {
            UI.success(L("On-device recognition is available; recordings never leave this Mac.", "本机离线识别可用，录音不会离开这台 Mac。"))
        } else if availability != .noOnDeviceModel {
            UI.warn(L("The speech model for \(v.language) is not on this Mac yet. Click Download in the DeepDive window.", "这台 Mac 还没有 \(v.language) 的语音模型：请在 DeepDive 窗口里点“下载”。"))
            exit(2)
        } else {
            UI.warn(L("No on-device speech model for \(v.language) yet: turn on Dictation in System Settings → Keyboard → Dictation and choose this language.", "还没有 \(v.language) 的离线识别模型：在 系统设置 → 键盘 → 听写 里打开听写并选择这个语言。"))
            exit(2)
        }
    }

case nil where Bundle.main.bundleIdentifier != nil:
    DeepDiveApp.main()

default:
    usage()
    exit(arguments.isEmpty ? 0 : 1)
}
