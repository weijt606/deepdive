import AppKit
import SwiftUI
import Testing

@testable import deepdive

/// Renders the window and the status bar in typical states to PNG files, for reviewing the UI without
/// running the app. Skipped unless DEEPDIVE_SNAPSHOTS is set to an output folder:
///   DEEPDIVE_UI_LANG=en DEEPDIVE_SNAPSHOTS=/tmp/deepdive-ui/en swift test --filter SnapshotTests
@Suite("UI snapshots", .enabled(if: ProcessInfo.processInfo.environment["DEEPDIVE_SNAPSHOTS"] != nil))
@MainActor
struct SnapshotTests {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DEEPDIVE_SNAPSHOTS"] ?? "/dev/null")

    static let allSet: [SetupItem] = [
        SetupItem(kind: .apiKey, title: "API key", detail: L("Configured", "已配置"), ok: true, required: true, action: nil),
        SetupItem(kind: .accessibility, title: L("Accessibility", "辅助功能"), detail: L("Allowed", "已允许"), ok: true, required: true, action: nil),
    ]
    static let voiceMissing: [SetupItem] = allSet + [
        SetupItem(kind: .microphone, title: L("Microphone", "麦克风"), detail: L("Needed for voice; records only while you hold the talk key", "语音输入需要；只在你按住说话键时录音"), ok: false, required: false, action: L("Allow", "允许")),
        SetupItem(kind: .speech, title: L("Speech Recognition", "语音识别"), detail: L("Allowed (recognized on this Mac only)", "已允许（只在本机识别）"), ok: true, required: false, action: nil),
        SetupItem(kind: .voiceModel, title: L("On-device speech model for English (US)", "中文（普通话） 离线识别模型"), detail: L("Turn on Dictation in System Settings → Keyboard, add English (US) and wait for the download", "在 系统设置 → 键盘 → 听写 里打开听写，添加「中文（普通话）」，等模型下载完"), ok: false, required: false, action: L("Open Dictation Settings", "打开听写设置")),
    ]
    static let needsAX: [SetupItem] = [
        SetupItem(kind: .apiKey, title: "API key", detail: L("Configured", "已配置"), ok: true, required: true, action: nil),
        SetupItem(kind: .accessibility, title: L("Accessibility", "辅助功能"), detail: L("Required: reads windows, clicks and types", "必需：用来读取窗口、点击和输入"), ok: false, required: true, action: L("Allow…", "去允许")),
    ]

    func render<V: View>(_ view: V, size: NSSize, name: String, dark: Bool = false) throws {
        _ = NSApplication.shared
        // Offscreen rendering does not draw the window background, so draw it in the view.
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name + ".png"))
    }

    @Test func settings() throws {
        let model = AppModel(preview: true)
        try render(SettingsView(model: model), size: NSSize(width: 500, height: 470), name: "6-settings-first-run")
        try render(SettingsView(model: model), size: NSSize(width: 500, height: 470), name: "6-settings-dark", dark: true)
    }

    @Test func window() throws {
        let size = NSSize(width: 540, height: 620)
        let model = AppModel(preview: true)

        model.preview(setup: Self.needsAX, trusted: false)
        try render(ContentView(model: model), size: size, name: "1-setup-needed")

        model.preview(setup: Self.voiceMissing)
        try render(ContentView(model: model), size: size, name: "2-empty-voice-setup")

        model.preview(setup: Self.allSet)
        try render(ContentView(model: model), size: size, name: "3-empty-ready", dark: true)

        let conversation = [
            LogEntry(kind: .user, text: L("Open Notes and write “buy milk tomorrow”", "打开备忘录，新建一条笔记，写上明天买牛奶"), viaVoice: true),
            LogEntry(kind: .action, text: L("Open app Notes", "打开应用 Notes")),
            LogEntry(kind: .action, text: L("Click [76] Button \"New Note\"", "点击 [76] Button \"New Note\"")),
            LogEntry(kind: .action, text: L("Type “buy milk tomorrow”", "输入「明天买牛奶」")),
            LogEntry(kind: .success, text: L("Added a note that says “buy milk tomorrow”.", "已在备忘录里新建笔记，内容是「明天买牛奶」。")),
            LogEntry(kind: .user, text: L("Search for DeepSeek in Safari", "在 Safari 里搜索 DeepSeek")),
            LogEntry(kind: .warn, text: L("🔒 iTerm2 is on the blocklist. Its content is not sent to the model.", "🔒 应用 iTerm2 在黑名单里，内容不会发给模型。")),
            LogEntry(kind: .action, text: L("Open app Safari", "打开应用 Safari")),
        ]
        model.preview(entries: conversation, setup: Self.allSet, running: true, hud: .acting(L("Click [12] TextField \"Search or enter website name\"", "点击 [12] TextField \"搜索或输入网站名称\"")))
        try render(ContentView(model: model), size: size, name: "4-conversation-running")

        model.preview(entries: Array(conversation.prefix(5)), setup: Self.allSet, listening: true, hud: .listening(L("Take this note and", "帮我把这条笔记")), level: 0.7)
        try render(ContentView(model: model), size: size, name: "5-listening", dark: true)
    }

    @Test func statusBar() throws {
        let model = AppModel(preview: true)
        let states: [(String, HUDState, Float)] = [
            ("listening", .listening(L("Open Notes and add a note", "打开备忘录，新建一条笔记")), 0.8),
            ("starting-mic", .startingMic, 0),
            ("listening-empty", .listening(""), 0.2),
            ("waiting-voice", .waiting(L("Say “yes” to go ahead, or use the buttons in the dialog", "请说“确认”执行，或点对话框里的按钮")), 0.8),
            ("recognizing", .recognizing(L("Open Notes and add a note", "打开备忘录，新建一条笔记")), 0),
            ("thinking", .thinking, 0),
            ("acting", .acting(L("Click [76] Button \"New Note\"", "点击 [76] Button \"New Note\"")), 0),
            ("waiting", .waiting(L("Please confirm: click “Send”", "需要你确认：点击「发送」")), 0),
            ("done", .done(L("Added a note that says “buy milk tomorrow”.", "已在备忘录里新建笔记，内容是「明天买牛奶」。")), 0),
            ("failed", .failed(L("This Mac has no on-device speech model for en-US yet. Turn on Dictation in System Settings → Keyboard", "这台 Mac 还没有 zh-CN 的离线语音识别模型。请在 系统设置 → 键盘 → 听写 里打开听写")), 0),
            ("hint", .hint(L("Hold right Option while you speak, then let go", "按住右 Option 不放，说完再松开")), 0),
        ]
        for (name, state, level) in states {
            model.preview(hud: state, level: level)
            try render(HUDView(model: model).background(Color(white: 0.85)), size: HUDController.size, name: "hud-" + name)
        }
        model.preview(hud: .thinking, thought: L("Notes is open. Next I click New Note and type the text", "备忘录已经打开，接下来点击新建笔记按钮，然后输入内容"))
        try render(HUDView(model: model).background(Color(white: 0.85)), size: HUDController.size, name: "hud-thinking-live")
        model.preview(hud: .acting(L("Click [76] Button \"New Note\"", "点击 [76] Button \"New Note\"")), thought: L("Notes is open. Next I add a note", "备忘录已经打开，接下来新建一条笔记"))
        try render(HUDView(model: model).background(Color(white: 0.85)), size: HUDController.size, name: "hud-acting-live")
        let spoken = String(repeating: L("open Notes and add a note, ", "打开备忘录新建一条笔记，"), count: 9) + L("and write buy milk tomorrow", "最后写上明天买牛奶")
        model.preview(hud: .listening(spoken), level: 0.7)
        try render(HUDView(model: model).background(Color(white: 0.85)), size: HUDController.size, name: "hud-listening-long")
        let reply = L("Tomorrow you have three events:\n- 10:00 Product weekly, room A\n- 14:30 New icon with design\n- 18:00 Gym\nNothing else before 14:30, so there is time to focus.", "明天有三个安排：\n- 10:00 产品周会，会议室 A\n- 14:30 和设计对齐新图标\n- 18:00 健身\n下午两点之前没有别的事，可以安排专注时间。")
        model.preview(hud: .done(reply))
        try render(HUDView(model: model).background(Color(white: 0.85)), size: HUDController.size, name: "hud-reply")
        model.preview(hud: .done(AppModel.reply(String(repeating: L("Even a long reply must stay inside the bar. ", "很长的回复也不能超出面板。"), count: 60))))
        try render(HUDView(model: model).background(Color(white: 0.85)), size: HUDController.size, name: "hud-reply-long")
    }

    static let sampleHistory: [HistoryEntry] = {
        let now = Date()
        return [
            HistoryEntry.make(task: L("Search for DeepSeek in Safari", "在 Safari 里搜索 DeepSeek"), result: .done, started: now.addingTimeInterval(-300), ended: now.addingTimeInterval(-282), steps: 4, viaVoice: false),
            HistoryEntry.make(task: L("Open Notes and write “buy milk tomorrow”", "打开备忘录，新建一条笔记，写上明天买牛奶"), result: .done, started: now.addingTimeInterval(-3600), ended: now.addingTimeInterval(-3571), steps: 6, viaVoice: true),
            HistoryEntry.make(task: L("Email Sam that tomorrow’s meeting moves to 3 pm", "给张三发邮件说明天的会改到下午三点"), result: .stopped, started: now.addingTimeInterval(-7200), ended: now.addingTimeInterval(-7150), steps: 7, viaVoice: false),
            HistoryEntry.make(task: L("Open Calendar and check what is planned for tomorrow", "打开日历，看看明天有什么安排"), result: .failed, started: now.addingTimeInterval(-90000), ended: now.addingTimeInterval(-89990), steps: 2, viaVoice: false),
        ]
    }()

    @Test func menuBarPanel() throws {
        let model = AppModel(preview: true)
        for entry in Self.sampleHistory.reversed() { model.history.record(entry) }
        model.preview(setup: Self.allSet)
        try render(PanelView(model: model), size: NSSize(width: PanelController.width, height: 300), name: "7-panel-ready")
        model.preview(setup: Self.allSet, running: true, hud: .acting(L("Click [12] TextField \"Search or enter website name\"", "点击 [12] TextField \"搜索或输入网站名称\"")))
        try render(PanelView(model: model), size: NSSize(width: PanelController.width, height: 300), name: "7-panel-running", dark: true)
    }

    @Test func historyAndPrivacy() throws {
        let model = AppModel(preview: true)
        for entry in Self.sampleHistory.reversed() { model.history.record(entry) }
        try render(HistoryListView(history: model.history), size: NSSize(width: 500, height: 520), name: "8-history")
        try render(PrivacySettingsView(model: model), size: NSSize(width: 500, height: 560), name: "9-privacy-settings")
    }

    static let sampleDraft: SkillDraft = {
        var draft = SkillDraft(task: "Open Notes and write buy milk tomorrow")
        let notes = "com.apple.Notes"
        draft.add(SkillStep(action: .openApp, value: "Notes"))
        draft.add(SkillStep(action: .click, app: notes, role: "AXButton", label: "New Note"))
        draft.add(SkillStep(action: .typeText, app: notes, focusedRole: "AXTextArea"), typed: "buy milk tomorrow")
        draft.add(.handOff)
        draft.add(SkillStep(action: .click, app: notes, role: "AXMenuItem", label: "Delete", confirm: true))
        return draft
    }()

    @Test func skills() throws {
        let model = AppModel(preview: true)
        try render(SaveSkillView(model: model, draft: Self.sampleDraft), size: NSSize(width: 520, height: 560), name: "11-save-skill")
        let names = ["buy milk tomorrow": "text"]
        let skill = try #require(Self.sampleDraft.skill(name: "New note", task: Self.sampleDraft.template(names: names), names: names))
        #expect(model.saveSkill(skill))
        try render(SkillsView(model: model, open: skill.id), size: NSSize(width: 520, height: 460), name: "12-skills")
        try render(SkillsView(model: model, renaming: skill), size: NSSize(width: 520, height: 320), name: "13-skill-rename")
    }

    @Test func consentDialog() throws {
        _ = NSApplication.shared
        let alert = ConsentPrompt.alert(for: ConsentRequest(
            bundleID: "com.apple.mail", name: L("Mail", "邮件"), appURL: URL(fileURLWithPath: "/System/Applications/Mail.app")))
        alert.layout()
        let view = try #require(alert.window.contentView)
        alert.window.appearance = NSAppearance(named: .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        // The alert draws its text only through the window's own display pass, so go through PDF.
        let image = try #require(NSImage(data: view.dataWithPDF(inside: view.bounds)))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.windowBackgroundColor.setFill()
        NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh).fill()
        image.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        NSGraphicsContext.restoreGraphicsState()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("10-consent-dialog.png"))
    }
}
