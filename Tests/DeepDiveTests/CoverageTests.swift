import Foundation
import Testing

@testable import deepdive

@Suite("Key combos")
struct KeyComboTests {
    @Test(arguments: [
        "cmd+delete", "CMD+DELETE", "Command+Delete", "command + backspace", " cmd + delete ",
        "⌘+delete", "option+delete", "opt+backspace", "⌥+delete", "alt+forwarddelete",
        "shift+cmd+delete", "cmd+shift+option+delete", "meta+delete", "super+backspace",
    ])
    func destructive(keys: String) {
        #expect(Agent.isDestructiveCombo(keys))
    }

    @Test(arguments: [
        "", "delete", "Backspace", "forwarddelete", "shift+delete", "ctrl+delete", "fn+delete",
        "cmd+d", "cmd+del", "cmd+deleted", "cmd", "cmd+z", "hyper+delete",
    ])
    func notDestructive(keys: String) {
        #expect(!Agent.isDestructiveCombo(keys))
    }

    @Test(arguments: ["return", "Return", "ENTER", "cmd+return", "cmd + enter", "shift+Return ", "ctrl+alt+enter"])
    func enter(keys: String) {
        #expect(Agent.isEnterCombo(keys))
    }

    @Test(arguments: ["", "cmd+r", "return+cmd", "returns", "kp_enter", "tab", "cmd+e"])
    func notEnter(keys: String) {
        #expect(!Agent.isEnterCombo(keys))
    }

    @Test(arguments: ["cmd+space", "ctrl+space", "Option + Space", "meta+space", "super+space"])
    func launcher(keys: String) {
        #expect(Agent.isLauncherCombo(keys))
    }

    @Test(arguments: ["space", "shift+space", "cmd+s"])
    func notLauncher(keys: String) {
        #expect(!Agent.isLauncherCombo(keys))
    }

    @Test(arguments: ["cmd+o", "CMD+Down", "command+arrowdown", "meta+o", "super+down"])
    func openFile(keys: String) {
        #expect(Agent.isOpenCombo(keys))
    }
}

@Suite("Thinking tags")
struct StripThinkingTests {
    @Test func removesSeveralBlocks() {
        #expect(Agent.stripThinking("<think>a</think>Hello <think>b</think>world") == "Hello world")
    }

    @Test func removesMultilineBlock() {
        #expect(Agent.stripThinking("<think>\nline 1\nline 2\n</think>\n\n完成。\n") == "完成。")
    }

    @Test func onlyThinkingLeavesEmpty() {
        #expect(Agent.stripThinking("<think>plan</think>") == "")
        #expect(Agent.stripThinking("  \n ") == "")
    }

    @Test func keepsTextWithoutClosingTag() {
        // An unclosed block is left as is rather than guessing where it ends.
        #expect(Agent.stripThinking("<think>unfinished") == "<think>unfinished")
        #expect(Agent.stripThinking("done </think>") == "done </think>")
    }

    @Test func tagsAreCaseSensitive() {
        #expect(Agent.stripThinking("<THINK>x</THINK>ok") == "<THINK>x</THINK>ok")
    }
}

@Suite("Risky labels: more cases")
struct MoreRiskTests {
    @Test(arguments: [
        "SEND", "Send Message", "删除文件", "Remove from Library", "Empty Trash", "清空废纸篓", "抹掉 Mac",
        "Pay Now", "付款", "Buy", "Purchase", "Checkout", "立即下单", "Place Order", "Submit", "提交申请",
        "Post", "发布", "发表评论", "Publish", "Transfer", "转账", "Sign Out", "退出登录", "Uninstall", "卸载",
        "Reset", "重置", "Format Disk", "Erase", "移除",
    ])
    func flagsRisky(label: String) {
        #expect(Policy.looksRisky(label))
    }

    @Test(arguments: [
        "", "New Note", "Search", "Cancel", "取消", "OK", "确定", "Save", "保存", "Open", "Close", "关闭",
        "Back", "返回", "Next", "下一步", "Settings", "设置", "Edit", "编辑", "Copy", "复制", "Share",
        "Reply", "回复", "Help", "帮助", "Refresh", "刷新", "搜索", "添加",
    ])
    func ignoresSafe(label: String) {
        #expect(!Policy.looksRisky(label))
    }

    /// Substring matching errs on the side of asking: these are flagged although they are harmless.
    @Test(arguments: ["Information", "Presets", "Sender", "Reorder", "Postpone"])
    func errsOnTheSideOfAsking(label: String) {
        #expect(Policy.looksRisky(label))
    }
}

@Suite("Secret detection")
struct LooksLikeSecretTests {
    @Test(arguments: [
        "123e4567-e89b-12d3-a456-426614174000",
        "123E4567-E89B-12D3-A456-426614174000",
        "/Users/x/Developer/project/Sources/DeepDive/Agent",
        "Sources/DeepDive/SecurityHardeningTests",
        "how-to-set-up-a-new-mac-for-development",
        "deepdive_open_source_mac_agent_release_notes",
        "abcdefghijklmnopqrstuvwxyzabcdefgh",
        "ABCDEFGHIJKLMNOPQRSTUVWXYZABCDEFGH",
        "a1b2c3d",
        "0123456789abcdef0123",
    ])
    func notSecret(run: String) {
        #expect(!Policy.looksLikeSecret(run))
    }

    @Test(arguments: [
        "aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5bC7d",
        "Zm9vYmFyMTIzNDU2Nzg5MEFCQ0RFRkdISUpLTE1O",
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "AbCdEf1234-GhIjKl5678_MnOpQr9012-StUvWx",
    ])
    func secret(run: String) {
        #expect(Policy.looksLikeSecret(run))
    }

    @Test func fullCommitHashIsMaskedOnPurpose() {
        // Many API tokens are long hex too, so a 40-character hash is treated as a secret.
        #expect(Policy.looksLikeSecret("9f86d081884c7d659a2feaa0c55ad015a3bf4f1b"))
    }

    @Test(arguments: [
        "https://example.com/items/123e4567-e89b-12d3-a456-426614174000",
        "Open /Users/x/Developer/project/Sources/DeepDive/Agent.swift",
        "https://github.com/apple/swift/commit/a1b2c3d",
        "https://blog.example.com/2026/12/how-to-set-up-a-new-mac-for-development",
    ])
    func redactKeepsOrdinaryText(text: String) {
        #expect(Policy.redact(text) == text)
    }

    @Test func redactMasksRandomRunInsideURL() {
        let out = Policy.redact("https://example.com/cb?code=aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5bC7d")
        #expect(out.contains("[REDACTED]"))
        #expect(out.hasPrefix("https://example.com/cb?code="))
    }
}

@Suite("Config file parsing")
struct ConfigParseTests {
    @Test func plainValues() {
        #expect(Config.parse("A=1\nB=two") == ["A": "1", "B": "two"])
    }

    @Test func skipsCommentsAndBlankLines() {
        let text = "# comment\n\n   # indented comment\nA=1\n\n"
        #expect(Config.parse(text) == ["A": "1"])
    }

    @Test func leavesOutEmptyValues() {
        #expect(Config.parse("A=\nB=  \nC=\"\"\nD=''") == [:])
    }

    @Test func keepsEqualsSignsInValue() {
        #expect(Config.parse("URL=https://x.example/v1?a=b&c=d") == ["URL": "https://x.example/v1?a=b&c=d"])
        #expect(Config.parse("K=abc==") == ["K": "abc=="])
    }

    @Test func trimsWhitespaceAroundKeyAndValue() {
        #expect(Config.parse("  A  =  1  \n\tB\t=\t2\t") == ["A": "1", "B": "2"])
    }

    @Test func removesMatchingQuotesOnly() {
        #expect(Config.parse("A=\"x y\"") == ["A": "x y"])
        #expect(Config.parse("A='x y'") == ["A": "x y"])
        #expect(Config.parse("A=\"  spaced  \"") == ["A": "  spaced  "])
        #expect(Config.parse("A=\"x'") == ["A": "\"x'"])
        #expect(Config.parse("A=\"") == ["A": "\""])
        #expect(Config.parse("A=it's") == ["A": "it's"])
    }

    @Test func acceptsExportPrefix() {
        #expect(Config.parse("export A=1") == ["A": "1"])
        #expect(Config.parse("export  A=1") == ["A": "1"])
        #expect(Config.parse("export\tA=1") == ["A": "1"])
        #expect(Config.parse("EXPORTED_A=1") == ["EXPORTED_A": "1"])
        #expect(Config.parse("exporter=1") == ["exporter": "1"])
    }

    @Test func ignoresLinesWithoutEquals() {
        #expect(Config.parse("just text\nA=1\nexport B") == ["A": "1"])
    }

    @Test func inlineHashIsPartOfTheValue() {
        // There are no trailing comments: an API key may contain "#".
        #expect(Config.parse("A=abc # note") == ["A": "abc # note"])
    }

    @Test func lastValueWins() {
        #expect(Config.parse("A=1\nA=2") == ["A": "2"])
    }

    @Test func handlesWindowsLineEndings() {
        #expect(Config.parse("A=1\r\nB=2\r\n") == ["A": "1", "B": "2"])
    }

    @Test func keysAreCaseSensitive() {
        #expect(Config.parse("deepdive_model=x") == ["deepdive_model": "x"])
    }
}
