import AppKit
import Foundation
import Testing

@testable import deepdive

private let policy = Policy(
    blockedBundleIDs: Policy.defaultBundleIDs,
    blockedBundlePrefixes: Policy.defaultBundlePrefixes,
    blockedNameWords: Policy.defaultNameWords,
    blockedDomains: Policy.defaultDomains)

/// A throwaway preferences domain per test.
private func freshDefaults() -> UserDefaults {
    let name = "deepdive.tests.consent.\(UUID().uuidString)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

private let mail = ConsentRequest(bundleID: "com.apple.mail", name: "邮件", appURL: nil)
private let notes = ConsentRequest(bundleID: "com.apple.Notes", name: "备忘录", appURL: nil)
private let terminal = ConsentRequest(bundleID: "com.apple.Terminal", name: "终端", appURL: nil)

/// Records how often the dialog was shown and answers with a fixed choice.
private final class FakeDialog: @unchecked Sendable {
    var answer: ConsentAnswer?
    var shown: [String] = []
    init(_ answer: ConsentAnswer?) { self.answer = answer }
    func gate(_ store: ConsentStore) -> ConsentGate {
        ConsentGate(store: store, ask: { [self] request in
            shown.append(request.name)
            return answer
        })
    }
}

@Suite("Per-app consent: decision order")
struct ConsentDecisionTests {
    @Test func blockedWinsOverEverything() {
        #expect(ConsentDecision.decide(blocked: true, enabled: true, alwaysAllowed: true, allowedForNow: true, deniedThisTask: false) == .blocked)
        #expect(ConsentDecision.decide(blocked: true, enabled: false, alwaysAllowed: false, allowedForNow: false, deniedThisTask: false) == .blocked)
    }

    @Test func storedAlwaysThenTemporaryThenAsk() {
        #expect(ConsentDecision.decide(blocked: false, enabled: true, alwaysAllowed: true, allowedForNow: false, deniedThisTask: false) == .allowed)
        #expect(ConsentDecision.decide(blocked: false, enabled: true, alwaysAllowed: false, allowedForNow: true, deniedThisTask: false) == .allowed)
        #expect(ConsentDecision.decide(blocked: false, enabled: true, alwaysAllowed: false, allowedForNow: false, deniedThisTask: true) == .denied)
        #expect(ConsentDecision.decide(blocked: false, enabled: true, alwaysAllowed: false, allowedForNow: false, deniedThisTask: false) == .ask)
    }

    @Test func turnedOffAllowsUnblockedApps() {
        #expect(ConsentDecision.decide(blocked: false, enabled: false, alwaysAllowed: false, allowedForNow: false, deniedThisTask: true) == .allowed)
    }

    @Test func keyIsBundleIDOrName() {
        #expect(ConsentRequest.key(bundleID: "com.apple.mail", name: "Mail") == "com.apple.mail")
        #expect(ConsentRequest.key(bundleID: nil, name: "Some Tool") == "name:some tool")
        #expect(ConsentRequest.key(bundleID: "", name: "X") == "name:x")
    }
}

@Suite("Per-app consent: gate")
struct ConsentGateTests {
    @Test func onByDefault() {
        #expect(ConsentStore(defaults: freshDefaults()).enabled)
    }

    @Test func temporaryApprovalLastsAcrossTasksUntilItIsEnded() async {
        let dialog = FakeDialog(.temporary)
        let gate = dialog.gate(ConsentStore(defaults: freshDefaults()))
        #expect(gate.blockReason(bundleID: mail.bundleID, name: mail.name, policy: policy) != nil)
        let first = await gate.ensure(mail, policy: policy)
        #expect(first.decision == .allowed && first.asked)
        let again = await gate.ensure(mail, policy: policy)
        #expect(again.decision == .allowed && !again.asked)
        #expect(gate.blockReason(bundleID: mail.bundleID, name: mail.name, policy: policy) == nil)
        #expect(dialog.shown == ["邮件"])
        // A new task does not ask again; other apps still do, and nothing is stored.
        gate.beginTask()
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .allowed)
        #expect(gate.decision(bundleID: notes.bundleID, name: notes.name, policy: policy) == .ask)
        #expect(gate.store.apps.isEmpty)
        #expect(gate.hasTemporary)
        gate.forgetTemporary()
        #expect(!gate.hasTemporary)
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .ask)
    }

    @Test func temporaryApprovalEndsAfterEightHours() {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let gate = ConsentGate(store: ConsentStore(defaults: freshDefaults()), now: { clock.now })
        gate.record(.temporary, for: mail)
        clock.now += 8 * 3600 - 1
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .allowed)
        clock.now += 1
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .ask)
        #expect(!gate.hasTemporary)
    }

    @Test func alwaysIsStoredAndSurvivesNewTasks() async {
        let store = ConsentStore(defaults: freshDefaults())
        let gate = FakeDialog(.always).gate(store)
        _ = await gate.ensure(mail, policy: policy)
        gate.beginTask()
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .allowed)
        #expect(store.apps.map(\.key) == ["com.apple.mail"])
        #expect(store.apps.first?.name == "邮件")
        // Other apps are still asked about.
        #expect(gate.decision(bundleID: notes.bundleID, name: notes.name, policy: policy) == .ask)
    }

    @Test func denyIsRememberedForTheTaskWithoutAskingAgain() async {
        let dialog = FakeDialog(.deny)
        let gate = dialog.gate(ConsentStore(defaults: freshDefaults()))
        #expect(await gate.ensure(mail, policy: policy).decision == .denied)
        #expect(await gate.ensure(mail, policy: policy).decision == .denied)
        #expect(dialog.shown.count == 1)
        #expect(gate.blockReason(bundleID: mail.bundleID, name: mail.name, policy: policy)?.contains(L("did not allow", "没有允许")) == true)
    }

    @Test func stoppedDialogRecordsNothingAndStaysClosed() async {
        let gate = FakeDialog(nil).gate(ConsentStore(defaults: freshDefaults()))
        let result = await gate.ensure(mail, policy: policy)
        #expect(result.decision == .ask)
        #expect(gate.blockReason(bundleID: mail.bundleID, name: mail.name, policy: policy) != nil)
    }

    @Test func noDialogMeansNotAllowed() async {
        let gate = ConsentGate(store: ConsentStore(defaults: freshDefaults()))
        #expect(await gate.ensure(mail, policy: policy).decision == .ask)
        #expect(gate.blockReason(bundleID: mail.bundleID, name: mail.name, policy: policy) != nil)
    }

    @Test func blockedAppsAreNeverOfferedEvenIfStored() async {
        let store = ConsentStore(defaults: freshDefaults())
        store.allow(key: "com.apple.Terminal", name: "终端")
        let dialog = FakeDialog(.always)
        let gate = dialog.gate(store)
        #expect(await gate.ensure(terminal, policy: policy).decision == .blocked)
        #expect(dialog.shown.isEmpty)
        // The blocklist itself refuses it; consent has nothing to add.
        #expect(policy.appBlockReason(bundleID: terminal.bundleID, name: terminal.name) != nil)
    }

    @Test func deepDiveItselfIsNeverOffered() async {
        let dialog = FakeDialog(.always)
        let gate = dialog.gate(ConsentStore(defaults: freshDefaults()))
        let own = ConsentRequest(bundleID: "local.deepdive.DeepDive", name: "DeepDive", appURL: nil)
        #expect(await gate.ensure(own, policy: policy).decision == .blocked)
        #expect(dialog.shown.isEmpty)
    }

    @Test func turnedOffSkipsTheDialog() async {
        let store = ConsentStore(defaults: freshDefaults())
        store.enabled = false
        let dialog = FakeDialog(.deny)
        let gate = dialog.gate(store)
        #expect(await gate.ensure(mail, policy: policy).decision == .allowed)
        #expect(dialog.shown.isEmpty)
    }
}

@Suite("Per-app consent: stored approvals")
struct ConsentStoreTests {
    @Test func encodeDecodeRoundTrip() {
        let apps = [
            AllowedApp(key: "com.apple.mail", name: "邮件", since: Date(timeIntervalSince1970: 1_800_000_000)),
            AllowedApp(key: "name:tool", name: "Tool", since: Date(timeIntervalSince1970: 1_800_000_100)),
        ]
        #expect(ConsentStore.decode(ConsentStore.encode(apps)) == apps)
    }

    @Test func unreadableDataMeansNothingAllowed() {
        #expect(ConsentStore.decode(Data("not json".utf8)).isEmpty)
        #expect(ConsentStore.decode(nil).isEmpty)
    }

    @Test func revokeRemovesOneApp() {
        let store = ConsentStore(defaults: freshDefaults())
        store.allow(key: "com.apple.mail", name: "邮件")
        store.allow(key: "com.apple.Notes", name: "备忘录")
        store.allow(key: "com.apple.mail", name: "邮件")  // no duplicates
        #expect(store.apps.count == 2)
        store.revoke("com.apple.mail")
        #expect(store.apps.map(\.key) == ["com.apple.Notes"])
        #expect(!store.isAlwaysAllowed("com.apple.mail"))
        store.revokeAll()
        #expect(store.apps.isEmpty)
    }

    @Test func revokedAppIsAskedAgain() async {
        let store = ConsentStore(defaults: freshDefaults())
        store.allow(key: mail.key, name: mail.name)
        let gate = ConsentGate(store: store)
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .allowed)
        store.revoke(mail.key)
        #expect(gate.decision(bundleID: mail.bundleID, name: mail.name, policy: policy) == .ask)
    }

    @Test func persistsAcrossInstances() {
        let defaults = freshDefaults()
        ConsentStore(defaults: defaults).allow(key: "com.apple.mail", name: "邮件")
        #expect(ConsentStore(defaults: defaults).isAlwaysAllowed("com.apple.mail"))
    }
}

@Suite("Per-app consent: dialog")
struct ConsentPromptTests {
    @Test func defaultButtonIsDeny() {
        #expect(ConsentPrompt.answer(for: .alertFirstButtonReturn) == .deny)
        #expect(ConsentPrompt.answer(for: .alertSecondButtonReturn) == .temporary)
        #expect(ConsentPrompt.answer(for: .alertThirdButtonReturn) == .always)
        #expect(ConsentPrompt.answer(for: .abort) == .deny)
    }

    @Test @MainActor func buttonsInOrder() {
        let alert = ConsentPrompt.alert(for: mail)
        #expect(alert.messageText == L("Allow DeepDive to operate “邮件”?", "允许 DeepDive 操作「邮件」吗？"))
        #expect(alert.buttons.map(\.title) == [L("Don't Allow", "不允许"), L("Allow for 8 Hours", "允许 8 小时"), L("Always Allow", "始终允许")])
    }
}
