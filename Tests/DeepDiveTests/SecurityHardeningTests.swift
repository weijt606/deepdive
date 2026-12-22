import Foundation
import Testing

@testable import deepdive

@Suite("Security hardening")
struct SecurityHardeningTests {
    @Test func logFileLeavesOutTypedTextAndModelText() {
        let typed = "输入 \"\(LogPrivacy.typed("my secret note"))\" 到 [62] TextArea"
        #expect(LogPrivacy.forFile(.action, typed) == "输入 \"\(L("(14 characters)", "（14 个字符）"))\" 到 [62] TextArea")
        // The window still shows the text: the marker is invisible.
        #expect(typed.filter { $0 != LogPrivacy.marker } == "输入 \"my secret note\" 到 [62] TextArea")
        #expect(LogPrivacy.forFile(.dim, "💭 the page says something private") == nil)
        #expect(LogPrivacy.forFile(.success, "Lunch is at the cafe on Main St") == L("Done (the summary is not logged)", "完成（总结不写入日志）"))
        #expect(!(LogPrivacy.forFile(.info, "❓ which account?") ?? "").contains("account"))
    }

    @Test func logFileDropsRawAPIRepliesAndRedactsSecrets() {
        let error = APIError(status: 529, body: "{\"echo\": \"private prompt\"}").localizedDescription
        let line = LogPrivacy.forFile(.error, error) ?? ""
        #expect(line.contains("529"))
        #expect(!line.contains("private prompt"))
        let task = LogPrivacy.forFile(.user, "use key sk-abcdefghijklmnopqrstuvwxyz0123456789") ?? ""
        #expect(!task.contains("sk-abcdefghijklmnopqrstuvwxyz0123456789"))
    }

    @Test func markerInsideTypedTextCannotUnhideTheRest() {
        let tricky = LogPrivacy.typed("a\u{2063}b")
        #expect(LogPrivacy.hideTyped("x \(tricky) y") == "x \(L("(2 characters)", "（2 个字符）")) y")
    }

    @Test func redirectsStayOnTheSameServer() {
        let base = URL(string: "https://api.example.com/v1/chat/completions")
        #expect(RedirectGuard.allows(from: base, to: URL(string: "https://API.example.com/v2/chat")))
        #expect(!RedirectGuard.allows(from: base, to: URL(string: "https://evil.example.net/v1")))
        #expect(!RedirectGuard.allows(from: base, to: URL(string: "http://api.example.com/v1")))
        #expect(!RedirectGuard.allows(from: base, to: URL(string: "https://api.example.com:8443/v1")))
        #expect(!RedirectGuard.allows(from: nil, to: base))
    }

    @Test func insecureAddressNeverGetsTheKey() async {
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: URL(string: "http://remote.example.com/v1")!, model: "m", vision: false))
        await #expect(throws: InsecureAddress.self) { try await client.chat(messages: [], tools: []) }
        await #expect(throws: InsecureAddress.self) { _ = try await client.listModels() }
    }

    @Test func openingASiteTheUserDidNotNameAsksFirst() {
        let tasks = "\n在 github.com 上找 deepdive"
        #expect(Agent.isKnownSite("github.com", tasks: tasks))
        #expect(Agent.isKnownSite("www.github.com", tasks: tasks))
        #expect(!Agent.isKnownSite("evil.example", tasks: tasks))
        // The page already open is not vouched for: it may be the one asking.
        #expect(!Agent.isKnownSite("docs.example.org", tasks: ""))
        #expect(!Agent.isKnownSite("", tasks: tasks))
        // Part of a named domain is not the domain.
        #expect(!Agent.isKnownSite("hub.com", tasks: tasks))
        #expect(!Agent.isKnownSite("github.co", tasks: tasks))
        #expect(!Agent.isKnownSite("github.com", tasks: "\n打开 github.com.evil.io"))
        #expect(Agent.isKnownSite("github.com", tasks: "\n打开 https://github.com/weijt606。"))
    }

    @Test func finderOpenMenuItemsAreRecognized() {
        #expect(Agent.isOpenMenuItem(role: "AXMenuItem", label: "Open"))
        #expect(Agent.isOpenMenuItem(role: "AXMenuItem", label: "打开方式"))
        #expect(!Agent.isOpenMenuItem(role: "AXMenuItem", label: "Copy"))
        #expect(!Agent.isOpenMenuItem(role: "AXButton", label: "Open"))
    }

    @Test(arguments: ["cmd+space", "command + space", "cmd+alt+space", "alt+space", "ctrl+space", "option + space"])
    func launcherShortcutsAreRisky(_ keys: String) {
        #expect(Agent.isLauncherCombo(keys))
    }

    @Test func otherShortcutsAreNotLaunchers() {
        #expect(!Agent.isLauncherCombo("space"))
        #expect(!Agent.isLauncherCombo("cmd+l"))
        #expect(Agent.isOpenCombo("cmd+o"))
        #expect(Agent.isOpenCombo("cmd+down"))
        #expect(!Agent.isOpenCombo("down"))
        #expect(!Agent.isOpenCombo("cmd+c"))
    }
}
