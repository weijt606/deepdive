import Foundation
import Testing

@testable import deepdive

// Regression tests for issues found in the pre-release security review.

private let policy = Policy(
    blockedBundleIDs: Policy.defaultBundleIDs,
    blockedBundlePrefixes: Policy.defaultBundlePrefixes,
    blockedNameWords: Policy.defaultNameWords,
    blockedDomains: Policy.defaultDomains)

@Suite("Review fixes: URL normalization")
struct URLNormalizationTests {
    @Test(arguments: [
        "https://dashboard.stripe.com./",
        "https://DASHBOARD.Stripe.COM/",
        "https://dashboard.stripe.com../payments",
        "https://github.com//settings/tokens",
        "https://github.com/foo/../settings/tokens",
        "https://github.com/%73ettings/tokens",
        "https://GitHub.com/Settings/Tokens",
    ])
    func blocksDisguisedURLs(url: String) {
        #expect(policy.urlBlockReason(URL(string: url)) != nil, "\(url) should be blocked")
    }

    @Test func stillAllowsOrdinaryGitHubPages() {
        #expect(policy.urlBlockReason(URL(string: "https://github.com/weijt606/deepdive")) == nil)
    }
}

@Suite("Review fixes: apps that could run code or approve prompts")
struct ScriptAppTests {
    @Test(arguments: [
        "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.shortcuts", "com.apple.ActivityMonitor",
        "com.apple.SecurityAgent", "com.apple.CoreServicesUIAgent", "com.apple.ScreenSharing",
        "com.microsoft.rdc.macos",
    ])
    func blocked(bundleID: String) {
        #expect(policy.appBlockReason(bundleID: bundleID, name: nil) != nil)
    }

    @Test(arguments: ["Script Editor", "脚本编辑器", "Shortcuts", "快捷指令", "Automator"])
    func blockedByNameWhenUnresolved(name: String) {
        #expect(policy.appBlockReason(bundleID: nil, name: name) != nil)
    }

    @Test(arguments: ["/Users/x/Downloads/evil.app", "~/Downloads/evil.app", "../evil", ""])
    func rejectsPathsAsAppNames(name: String) {
        #expect(!Policy.isPlainAppName(name))
    }

    @Test(arguments: ["Notes", "Google Chrome", "Safari.app", "备忘录"])
    func acceptsPlainAppNames(name: String) {
        #expect(Policy.isPlainAppName(name))
    }
}

@Suite("Review fixes: redaction")
struct RedactionFixTests {
    @Test func masksConfigStyleKeys() {
        #expect(Policy.redact("DEEPDIVE_API_KEY=abcdef123456").contains("[REDACTED]"))
        #expect(Policy.redact("OPENAI_API_KEY: xyz789").contains("[REDACTED]"))
    }

    @Test func masksPrivateKeyBodyLines() {
        let line = "MIIEowIBAAKCAQEAu1SU1LfVLPHCozMxH2Mo4lgOEePzNm0tRgeLezV6ffAt0gun"
        let withSlashes = "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAA+/MwAAAAtzc2g"
        #expect(Policy.redact(line).contains("[REDACTED]"))
        #expect(!Policy.redact(withSlashes).contains("AAAAABG5vbmUAAAAEbm9uZQ"))
    }

    @Test func leavesProviderHostnamesAlone() {
        let text = "Page URL: https://api.tokenfactory.nebius.com/v1"
        #expect(Policy.redact(text) == text)
    }
}

@Suite("Second review: redaction keeps URLs and paths readable")
struct RedactionFalsePositiveTests {
    @Test(arguments: [
        "Page URL: https://github.com/weijt606/deepdive/blob/main/Sources/DeepDive/Agent.swift",
        "/Users/someone/Documents/Projects/Quarterly/Reports/Final/Summary.pdf",
        "https://example.com/blog/how-to-build-an-open-source-computer-use-agent-on-macos",
        "[12] Text \"ThisIsAVeryLongCamelCaseIdentifierWithoutDigits\"",
    ])
    func keeps(text: String) {
        #expect(Policy.redact(text) == text, "over-redacted: \(Policy.redact(text))")
    }

    @Test(arguments: [
        "token 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
        "Xk29dLqP0zR7vB3mN8sT1wY6cH4jF5gA2eU9oI0pQ7rS",
        "MIIEowIBAAKCAQEAu1SU1LfVLPHCozMxH2Mo4lgOEePzNm0tRgeLezV6ffAt0gun",
    ])
    func stillMasks(text: String) {
        #expect(Policy.redact(text).contains("[REDACTED]"), "not redacted: \(text)")
    }
}

@Suite("Second review: special pages and app launching")
struct SpecialPageTests {
    @Test(arguments: [
        "file:///Users/x/.aws/credentials", "chrome://password-manager/passwords",
        "chrome://settings", "edge://settings/passwords", "view-source:https://example.com",
        "data:text/html,hi",
    ])
    func blocksNonWebPages(url: String) {
        #expect(policy.urlBlockReason(URL(string: url)) != nil, "\(url) should be blocked")
    }

    @Test(arguments: ["about:blank", "chrome://newtab/", "https://example.com"])
    func allowsBlankAndNewTab(url: String) {
        #expect(policy.urlBlockReason(URL(string: url)) == nil)
    }

    @Test func pageKeyIgnoresPathsAndFragments() {
        let a = Policy.pageKey(URL(string: "https://mail.google.com/mail/u/0/#inbox")!)
        let b = Policy.pageKey(URL(string: "https://Mail.Google.com./mail/u/0/#sent/abc")!)
        #expect(a == b)
    }

    @Test func findsSystemAppsOnlyInAppFolders() {
        #expect(Policy.installedApp(named: "Notes") != nil)
        #expect(Policy.installedApp(named: "Finder")?.path == "/System/Library/CoreServices/Finder.app")
        #expect(Policy.installedApp(named: "/Users/x/Downloads/Notes") == nil)
        #expect(!Policy.isInAppFolder(URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/Evil.app")))
        #expect(Policy.isInAppFolder(URL(fileURLWithPath: "/System/Applications/Notes.app")))
    }
}

@Suite("Second review: keyboard shortcuts")
struct ShortcutTests {
    @Test(arguments: ["cmd+delete", "shift+cmd+delete", "cmd+option+backspace", "Cmd + Delete"])
    func destructive(keys: String) {
        #expect(Agent.isDestructiveCombo(keys))
    }

    @Test(arguments: ["delete", "backspace", "cmd+c", "cmd+shift+t"])
    func notDestructive(keys: String) {
        #expect(!Agent.isDestructiveCombo(keys))
    }

    @Test func detectsEnter() {
        #expect(Agent.isEnterCombo("return"))
        #expect(Agent.isEnterCombo("cmd+enter"))
        #expect(!Agent.isEnterCombo("cmd+r"))
    }
}
