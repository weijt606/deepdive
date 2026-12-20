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
            kind: .apiKey, title: "API key",
            detail: apiKey ? "已配置" : "在 \(Config.file.path) 里填写 DEEPDIVE_API_KEY，然后重新打开 DeepDive",
            ok: apiKey, required: true, action: apiKey ? nil : "在访达中显示"))
        let trusted = AXIsProcessTrusted()
        items.append(SetupItem(
            kind: .accessibility, title: "辅助功能",
            detail: trusted ? "已允许：可以读取窗口、点击和输入" : "必需：用来读取窗口、点击和输入",
            ok: trusted, required: true, action: trusted ? nil : "去允许"))
        if voice {
            let mic = AVCaptureDevice.authorizationStatus(for: .audio)
            items.append(SetupItem(
                kind: .microphone, title: "麦克风",
                detail: mic == .authorized ? "已允许" : "语音输入需要；只在你按住说话键时录音",
                ok: mic == .authorized, required: false, action: mic == .authorized ? nil : (mic == .notDetermined ? "允许" : "去设置")))
            let speech = SFSpeechRecognizer.authorizationStatus()
            items.append(SetupItem(
                kind: .speech, title: "语音识别",
                detail: speech == .authorized ? "已允许（只在本机识别）" : "语音输入需要；只在本机识别，录音不上传",
                ok: speech == .authorized, required: false, action: speech == .authorized ? nil : (speech == .notDetermined ? "允许" : "去设置")))
            let availability = SpeechInput.availability(language)
            let name = VoiceSettings.languageName(language)
            let detail: String = switch availability {
            case .ready: "已安装"
            case .noOnDeviceModel: "在 系统设置 → 键盘 → 听写 里打开听写，添加「\(name)」，等模型下载完"
            case .unsupported: "系统不支持这个语言的语音识别，请换一个语言"
            }
            items.append(SetupItem(
                kind: .voiceModel, title: "\(name) 离线识别模型",
                detail: detail,
                ok: availability == .ready, required: false, action: availability == .noOnDeviceModel ? "打开听写设置" : nil))
        }
        if vision {
            let screen = CGPreflightScreenCaptureAccess()
            items.append(SetupItem(
                kind: .screen, title: "屏幕录制（可选）",
                detail: screen ? "已允许：模型可以截取当前窗口" : "允许后，读不出界面时模型可以截当前窗口来看；不允许也能用",
                ok: screen, required: false, action: screen ? nil : "去允许"))
        }
        return items
    }

    static func fix(_ kind: SetupItem.Kind) async {
        switch kind {
        case .apiKey:
            let dir = Config.file.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let exists = FileManager.default.fileExists(atPath: Config.file.path)
            NSWorkspace.shared.activateFileViewerSelecting([exists ? Config.file : dir])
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
