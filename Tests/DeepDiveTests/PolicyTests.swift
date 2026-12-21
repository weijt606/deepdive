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
        // Added for #4
        "org.tabby", "com.ledger.live", "com.docker.docker", "com.apple.ScreenContinuity",
        "com.apple.findmy", "com.apple.MigrateAssistant",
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
        #expect(policy.appBlockReason(bundleID: nil, name: "Enpass") != nil)
        #expect(policy.appBlockReason(bundleID: nil, name: "Proton Pass") != nil)
        #expect(policy.appBlockReason(bundleID: nil, name: "iPhone Mirroring") != nil)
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
        // Added for #4
        "https://console.firebase.google.com/project/x",
        "https://myaccount.google.com/security",
        "https://passwords.google.com/",
        "https://www.icloud.com/find",
        "https://account.microsoft.com/security",
        "https://account.proton.me/u/0/pass",
        "https://pass.proton.me/",
        "https://acme.1password.com/vaults",
        "https://my.1password.eu/",
        "https://vault.bitwarden.eu/#/vault",
        "https://lastpass.com/vault/",
        "https://app.dashlane.com/",
        "https://console.mistral.ai/api-keys",
        "https://openrouter.ai/settings/keys",
        "https://aistudio.google.com/apikey",
        "https://aistudio.google.com/app/apikey",
        "https://huggingface.co/settings/tokens",
        "https://gitlab.com/-/profile/personal_access_tokens",
        "https://www.npmjs.com/settings/x/tokens",
        "https://pypi.org/manage/account/token/",
    ])
    func blocksConsoles(url: String) {
        #expect(policy.urlBlockReason(URL(string: url)) != nil)
    }

    @Test(arguments: [
        "https://github.com/apple/swift",
        "https://www.amazon.com/",
        "https://example.com/settings",
        "https://notvercel.com/",
        // Neighbours of the #4 entries stay readable.
        "https://www.icloud.com/notes",
        "https://huggingface.co/models",
        "https://www.npmjs.com/package/swift",
        "https://pypi.org/project/requests/",
        "https://openrouter.ai/models",
        "https://aistudio.google.com/prompts/new_chat",
        "https://lastpass.com/pricing",
        "https://not1password.com/",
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
