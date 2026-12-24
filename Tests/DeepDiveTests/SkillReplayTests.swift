import Foundation
import Testing
@testable import deepdive

private let notes = "com.apple.Notes"

@Suite("Running a skill")
struct SkillReplayTests {
    private let desktop = FakeBackend()
    private let host = FakeHost()
    private static let clickNew = SkillStep(action: .click, app: notes, role: "AXButton", label: "New Note")
    private static let typeText = SkillStep(action: .typeText, app: notes, focusedRole: "AXTextArea", parameter: "text")

    /// Runs a skill. The scripted model only ever finishes, so everything done to the desktop came from the
    /// skill. `asked` holds the requests the model got.
    private func run(_ steps: [SkillStep], task: String = "Write {text}", values: [String: String] = ["text": "hi"],
                     consent: ConsentGate? = nil) async throws -> (outcome: RunOutcome, done: [String], asked: [String]) {
        let server = try await MockServer([try toolReply("finish", ["summary": "ok"])])
        defer { server.stop() }
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: server.baseURL, model: "m", vision: false, stream: false))
        let agent = Agent(client: client, policy: fakePolicy, host: host, backend: desktop)
        agent.consent = consent
        let skill = Skill(name: "s", task: task, parameters: ["text"], steps: steps, created: Date())
        let outcome = await agent.run(skill: skill, values: values)
        #expect(desktop.actions.last == "ended")
        #expect(agent.recording == nil)
        return (outcome, desktop.actions.filter { $0 != "ended" }, server.requests)
    }

    @Test func aMatchingSkillNeedsNoModel() async throws {
        let r = try await run([Self.clickNew, Self.typeText, SkillStep(action: .pressKeys, app: notes, value: "cmd+s")])
        #expect(r.outcome == .finished)
        #expect(r.done == ["press 1", "type h", "type i", "keys cmd+s"])
        #expect(r.asked.isEmpty)
    }

    @Test func aRecordedTaskCanBeReplayedFromItsFile() async throws {
        let server = try await MockServer([try toolReply("click", ["element_id": 1]), try toolReply("type_text", ["text": "yo"]), try toolReply("finish", [:])])
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: server.baseURL, model: "m", vision: false, stream: false))
        let agent = Agent(client: client, policy: fakePolicy, host: host, backend: desktop)
        await agent.run(task: "write yo")
        server.stop()
        let saved = try #require(agent.recording?.skill(name: "n", task: "write {text}", names: ["yo": "text"]))
        let loaded = try #require(SkillStore.decode(try SkillStore.encode(saved)))
        desktop.actions = []
        #expect(try await run(loaded.steps).done == ["press 1", "type h", "type i"])
    }

    @Test func theModelTakesOverWhereTheScreenDiffers() async throws {
        let missing = SkillStep(action: .click, app: notes, role: "AXButton", label: "Share")
        let r = try await run([Self.clickNew, missing, Self.typeText])
        #expect(r.done == ["press 1"])
        let request = try #require(r.asked.first)
        #expect(r.asked.count == 1)
        #expect(request.contains("Task: Write hi"))
        #expect(request.contains("already done: Click Button “New Note”"))
        #expect(request.contains("next: Click Button “Share”"))
    }

    @Test func aCheckedMenuItemIsNotSwitchedOff() async throws {
        desktop.shown = [("AXMenuItem", "Bold")]
        let bold = SkillStep(action: .click, app: notes, role: "AXMenuItem", label: "Bold")
        #expect(try await run([bold]).done == ["press 1"])
        desktop.actions = []
        desktop.marked = ["Bold"]
        let r = try await run([bold])
        #expect(r.done.isEmpty && r.asked.count == 1)
        #expect(r.asked.first?.contains("next: Click MenuItem “Bold”") == true)
    }

    @Test func aStepLeftToTheModelGoesToTheModel() async throws {
        let r = try await run([.handOff, Self.clickNew])
        #expect(r.done.isEmpty && r.asked.count == 1)
    }

    @Test func anEmptySkillIsNotDone() async throws {
        #expect(try await run([]).asked.count == 1)
    }

    @Test func anEmptyValueIsWrittenByTheModel() async throws {
        let r = try await run([Self.typeText], values: [:])
        #expect(r.done.isEmpty)
        #expect(r.asked.first?.contains("for you to write: text") == true)
    }

    @Test func twoLikeElementsAreNoMatch() async throws {
        desktop.shown = [("AXButton", "New Note"), ("AXButton", "New Note")]
        #expect(try await run([Self.clickNew]).done.isEmpty)
    }

    @Test func anotherAppOrPageIsNoMatch() async throws {
        desktop.front = FakeBackend.safari
        #expect(try await run([Self.clickNew]).done.isEmpty)
        var onPage = Self.clickNew
        onPage.app = "com.apple.Safari"
        onPage.pages = ["example.com"]
        desktop.pages = [URL(string: "https://evil.example/")!]
        #expect(try await run([onPage]).done.isEmpty)
        desktop.pages = [URL(string: "https://example.com/x")!]
        #expect(try await run([onPage]).done == ["press 1"])
    }

    @Test func anotherFocusIsNoMatchForTyping() async throws {
        desktop.focused = ElementSummary(role: "AXTextField")
        #expect(try await run([Self.typeText]).done.isEmpty)
        desktop.focused = ElementSummary(role: "AXTextArea", subrole: "AXSecureTextField")
        #expect(try await run([Self.typeText]).done.isEmpty)
    }

    // MARK: - A skill cannot approve anything

    @Test func aDeclineEndsTheSkillWithoutTheModel() async throws {
        desktop.shown = [("AXButton", "Delete")]
        let delete = SkillStep(action: .click, app: notes, role: "AXButton", label: "Delete")
        let r = try await run([delete, Self.typeText])
        #expect(r.outcome == .stopped)
        #expect(r.done.isEmpty && r.asked.isEmpty)
        #expect(host.asked.count == 1)
        host.approve = true
        desktop.actions = []
        #expect(try await run([delete]).done == ["press 1"])
        #expect(host.asked.count == 2)
    }

    @Test func aStepThatAskedWhenRecordedAsksAgain() async throws {
        var step = Self.clickNew
        step.confirm = true
        #expect(try await run([step]).done.isEmpty)
        #expect(host.asked.count == 1)
    }

    @Test func aSiteInTheSkillsTextAsksButOneTypedNowDoesNot() async throws {
        let open = SkillStep(action: .openURL, value: "https://example.com/")
        #expect(try await run([open], task: "Open example.com").done.isEmpty)
        #expect(host.asked.count == 1)
        #expect(try await run([open], values: ["text": "example.com"]).done == ["open https://example.com/"])
        #expect(host.asked.count == 1)
    }

    @Test func blockedAppsStayBlocked() async throws {
        #expect(try await run([SkillStep(action: .openApp, value: "Terminal")]).done.isEmpty)
        desktop.front = FakeBackend.terminal
        #expect(try await run([SkillStep(action: .pressKeys, app: "com.apple.Terminal", value: "cmd+n")]).done.isEmpty)
    }

    @Test func consentIsAskedAndADenialHolds() async throws {
        let suite = "deepdive.tests.skill.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = ConsentGate(store: ConsentStore(defaults: defaults), ask: { [host] _ in host.asked.append("consent"); return .deny })
        #expect(try await run([Self.clickNew], consent: gate).done.isEmpty)
        #expect(host.asked == ["consent"])
    }

    @Test func stoppingEndsItBeforeTheNextStep() async throws {
        let agent = Agent(client: LLMClient(config: LLMConfig(apiKey: "k", baseURL: URL(string: "http://127.0.0.1:9")!, model: "m", vision: false, stream: false)),
                          policy: fakePolicy, host: host, backend: desktop)
        let skill = Skill(name: "s", task: "t", parameters: ["text"], steps: [Self.typeText, Self.clickNew], created: Date())
        desktop.whileTyping = { withUnsafeCurrentTask { $0?.cancel() } }
        #expect(await Task { await agent.run(skill: skill, values: ["text": "a"]) }.value == .stopped)
        #expect(desktop.actions == ["type a", "ended"])
    }
}
