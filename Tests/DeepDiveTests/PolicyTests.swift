import Foundation
import Testing

@testable import deepdive

private let policy = Policy(
    blockedBundleIDs: Policy.defaultBundleIDs,
    blockedBundlePrefixes: Policy.defaultBundlePrefixes,
    blockedNameWords: Policy.defaultNameWords,
    blockedDomains: Policy.defaultDomains)

@Suite("Blocked apps")
struct AppBlockTests {
    @Test(arguments: [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.1password.1password",
        "com.apple.systempreferences", "com.microsoft.VSCode", "com.jetbrains.intellij",
        "local.deepdive.DeepDive",
    ])
    func blocksSensitiveApps(bundleID: String) {
        #expect(policy.appBlockReason(bundleID: bundleID, name: nil) != nil)
    }

    @Test(arguments: ["com.apple.Notes", "com.apple.Safari", "com.google.Chrome", "com.apple.finder"])
    func allowsEverydayApps(bundleID: String) {
        #expect(policy.appBlockReason(bundleID: bundleID, name: nil) == nil)
    }

    @Test func fallsBackToNameWhenBundleIsUnknown() {
        #expect(policy.appBlockReason(bundleID: nil, name: "Terminal") != nil)
        #expect(policy.appBlockReason(bundleID: nil, name: "终端") != nil)
        #expect(policy.appBlockReason(bundleID: nil, name: "Notes") == nil)
    }

    @Test func knownBundleIDTakesPrecedenceOverName() {
        // An allowed app whose name merely contains a blocked word is not blocked.
        #expect(policy.appBlockReason(bundleID: "com.example.WarpSpeedGame", name: "Warp Speed") == nil)
    }
}

@Suite("Blocked sites")
struct URLBlockTests {
    @Test(arguments: [
        "https://console.aws.amazon.com/ec2",
        "https://us-east-1.console.aws.amazon.com/",
        "https://dash.cloudflare.com/abc",
        "https://github.com/settings/tokens",
        "https://platform.openai.com/api-keys",
    ])
    func blocksConsoles(url: String) {
        #expect(policy.urlBlockReason(URL(string: url)) != nil)
    }

    @Test(arguments: [
        "https://github.com/apple/swift",
        "https://www.amazon.com/",
        "https://example.com/settings",
        "https://notvercel.com/",
    ])
    func allowsOrdinaryPages(url: String) {
        #expect(policy.urlBlockReason(URL(string: url)) == nil)
    }

    @Test func nilURLIsAllowed() {
        #expect(policy.urlBlockReason(nil) == nil)
    }
}

/// Sample secrets, split so source scanners do not flag them as real credentials.
private let secretSamples: [String] = [
    "key " + "sk-" + "abcdefghijklmnopqrstuvwx123",
    "AKIA" + "ABCDEFGHIJKLMNOP",
    "ghp" + "_abcdefghijklmnopqrstuvwxyz0123456789",
    ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"].joined(separator: "."),
    "password: hunter2",
    "API_KEY=abc123",
    "-----BEGIN RSA " + "PRIVATE KEY-----",
]

@Suite("Secret redaction")
struct RedactionTests {
    @Test(arguments: secretSamples)
    func masksSecrets(text: String) {
        let out = Policy.redact(text)
        #expect(out.contains("[REDACTED]"), "not redacted: \(out)")
    }

    @Test func keepsOrdinaryText() {
        let text = "[3] Button \"New Note\"\n[4] Text \"明天买牛奶\"\nPage URL: https://github.com/apple/swift"
        #expect(Policy.redact(text) == text)
    }
}

@Suite("Risky labels")
struct RiskTests {
    @Test(arguments: ["Send", "发送", "Delete Account", "立即支付", "Submit order"])
    func flagsRiskyLabels(label: String) {
        #expect(Policy.looksRisky(label))
    }

    @Test(arguments: ["New Note", "Search", "Back", "打开"])
    func ignoresSafeLabels(label: String) {
        #expect(!Policy.looksRisky(label))
    }
}
