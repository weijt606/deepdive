import AppKit
import ApplicationServices
import AVFoundation
import Speech

/// One line of the setup checklist shown in the window.
struct SetupItem: Identifiable, Equatable {
    enum Kind: String {
        case apiKey, accessibility, microphone, speech, voiceModel, screen
    }

    let kind: Kind
    let title: String
    let detail: String
    let ok: Bool
    /// Required for DeepDive to work at all (as opposed to voice or screenshots).
    let required: Bool
    let action: String?

    var id: Kind { kind }
}

/// Permission and setup checks. None of these prompt the user; `fix` does, when asked to.
@MainActor
enum Setup {
    static func items(apiKey: Bool, voice: Bool, language: String, vision: Bool) -> [SetupItem] {
        var items: [SetupItem] = []
        items.append(SetupItem(
            kind: .apiKey, title: L("Model and API key", "模型与 API key"),
            detail: apiKey ? L("Set up", "已设置") : L("Required: choose a model provider and enter your API key", "必需：选择模型服务商，填入你的 API key"),
            ok: apiKey, required: true, action: apiKey ? nil : L("Set Up", "去设置")))
        let trusted = AXIsProcessTrusted()
        items.append(SetupItem(
            kind: .accessibility, title: L("Accessibility", "辅助功能"),
            detail: trusted ? L("Allowed: can read windows, click and type", "已允许：可以读取窗口、点击和输入") : L("Required: used to read windows, click and type", "必需：用来读取窗口、点击和输入"),
            ok: trusted, required: true, action: trusted ? nil : L("Allow", "去允许")))
        if voice {
            let mic = AVCaptureDevice.authorizationStatus(for: .audio)
            items.append(SetupItem(
                kind: .microphone, title: L("Microphone", "麦克风"),
                detail: mic == .authorized ? L("Allowed", "已允许") : L("Needed for voice input; records only while you hold the talk key", "语音输入需要；只在你按住说话键时录音"),
                ok: mic == .authorized, required: false, action: mic == .authorized ? nil : (mic == .notDetermined ? L("Allow", "允许") : L("Set Up", "去设置"))))
            let speech = SFSpeechRecognizer.authorizationStatus()
            items.append(SetupItem(
                kind: .speech, title: L("Speech Recognition", "语音识别"),
                detail: speech == .authorized ? L("Allowed (on this Mac only)", "已允许（只在本机识别）") : L("Needed for voice input; runs on this Mac, recordings are not uploaded", "语音输入需要；只在本机识别，录音不上传"),
                ok: speech == .authorized, required: false, action: speech == .authorized ? nil : (speech == .notDetermined ? L("Allow", "允许") : L("Set Up", "去设置"))))
            let availability = SpeechInput.availability(language)
            let name = VoiceSettings.languageName(language)
            let detail: String = switch availability {
            case .ready: L("Installed", "已安装")
            case .noOnDeviceModel: L("Turn on Dictation in System Settings → Keyboard → Dictation, add “\(name)” and wait for the model to download", "在 系统设置 → 键盘 → 听写 里打开听写，添加「\(name)」，等模型下载完")
            case .downloadable: L("Needed for voice input in this language. macOS downloads the model from Apple; speech is then recognized on this Mac", "用这个语言说话需要它。模型由 macOS 从 Apple 下载，之后只在本机识别")
            case .downloading(let fraction): fraction > 0 ? L("Downloading: \(Int(fraction * 100))%", "正在下载：\(Int(fraction * 100))%") : L("Downloading…", "正在下载…")
            case .unsupported: L("macOS has no speech recognition for this language. Choose another one", "系统不支持这个语言的语音识别，请换一个语言")
            }
            let action: String? = switch availability {
            case .noOnDeviceModel: L("Open Dictation Settings", "打开听写设置")
            case .downloadable: L("Download", "下载")
            default: nil
            }
            items.append(SetupItem(
                kind: .voiceModel, title: L("On-device speech model: \(name)", "\(name) 离线识别模型"),
                detail: detail,
                ok: availability == .ready, required: false, action: action))
        }
        if vision {
            let screen = CGPreflightScreenCaptureAccess()
            items.append(SetupItem(
                kind: .screen, title: L("Screen Recording (optional)", "屏幕录制（可选）"),
                detail: screen ? L("Allowed: the model can capture the current window", "已允许：模型可以截取当前窗口") : L("Lets the model capture the current window when it cannot read the interface; DeepDive also works without it", "允许后，读不出界面时模型可以截当前窗口来看；不允许也能用"),
                ok: screen, required: false, action: screen ? nil : L("Allow", "去允许")))
        }
        return items
    }

    static func fix(_ kind: SetupItem.Kind) async {
        switch kind {
        case .apiKey:
            break  // The app opens its settings panel for this one (AppModel.fix).
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            openPrivacy("Privacy_Accessibility")
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                openPrivacy("Privacy_Microphone")
            }
        case .speech:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
            } else {
                openPrivacy("Privacy_SpeechRecognition")
            }
        case .voiceModel:
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
        case .screen:
            if !CGRequestScreenCaptureAccess() { openPrivacy("Privacy_ScreenCapture") }
        }
    }

    private static func openPrivacy(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }
}
