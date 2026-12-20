import AppKit
import Speech
import SwiftUI

// The GUI app is the only part that operates the Mac; it must be started with `open DeepDive.app`
// so macOS grants Accessibility to DeepDive itself rather than to the terminal that launched it.
// From a terminal, only the diagnostics below run; they need no special permissions.

let arguments = Array(CommandLine.arguments.dropFirst())

func usage() {
    print("""
    DeepDive \(DeepDive.version) — 用 DeepSeek 操作你的 Mac

    启动应用：  open DeepDive.app        （在窗口里输入任务）

    终端诊断命令（不需要任何系统权限）：
      deepdive --check            测试模型接口和工具调用
      deepdive --models [关键词]   列出接口上可用的模型
      deepdive --policy           查看黑名单
      deepdive --voice            查看语音设置和本机识别模型

    配置文件：\(Config.file.path)
    """)
}

func runDiagnostics(_ body: @escaping () async -> Int32) -> Never {
    setvbuf(stdout, nil, _IONBF, 0)
    Task { exit(await body()) }
    RunLoop.main.run()
    exit(0)
}

func loadClient() -> LLMClient? {
    guard let config = LLMConfig.load() else {
        UI.error("没有找到 API key。请在 DeepDive 窗口的“模型与 API 设置”里填写，或在 \(Config.file.path) 里填写 DEEPDIVE_API_KEY。")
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
            print(ids.isEmpty ? "（没有匹配的模型）" : ids.joined(separator: "\n"))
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
        UI.info("接口：\(config.baseURL.absoluteString)  模型：\(config.model)  截图：\(config.vision ? "开" : "关")")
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
                UI.success(String(format: "工具调用正常：%@ %@，用时 %.1fs", name, call?["arguments"]?.string ?? "", seconds))
                return 0
            }
            UI.warn("模型回复了，但没有调用工具（这个模型可能不支持 tool calling）：\(reply["content"]?.string ?? "")")
            return 2
        } catch {
            UI.error(error.localizedDescription)
            return 1
        }
    }

case "--policy":
    let p = Policy.load()
    print("屏蔽的应用（bundle id）：\n  " + p.blockedBundleIDs.sorted().joined(separator: "\n  "))
    print("屏蔽的 bundle id 前缀：" + p.blockedBundlePrefixes.joined(separator: ", "))
    print("屏蔽的网站：\n  " + p.blockedDomains.joined(separator: "\n  "))
    print("\n在配置文件里用 DEEPDIVE_BLOCK_APPS / DEEPDIVE_ALLOW_APPS / DEEPDIVE_BLOCK_DOMAINS（逗号分隔）调整。")

case "--voice":
    let v = VoiceSettings.load()
    print("语音：\(v.enabled ? "开" : "关")  识别语言：\(v.language)  按住说话键：\(v.talkKey.rawValue)  语音播报：\(v.speak.rawValue)")
    if v.enabled {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: v.language))
        if recognizer == nil {
            UI.error("系统不支持 \(v.language) 的语音识别。")
            exit(1)
        } else if recognizer?.supportsOnDeviceRecognition == true {
            UI.success("本机离线识别可用，录音不会离开这台 Mac。")
        } else {
            UI.warn("还没有 \(v.language) 的离线识别模型：在 系统设置 → 键盘 → 听写 里打开听写并选择这个语言。")
            exit(2)
        }
    }

case nil where Bundle.main.bundleIdentifier != nil:
    DeepDiveApp.main()

default:
    usage()
    exit(arguments.isEmpty ? 0 : 1)
}
