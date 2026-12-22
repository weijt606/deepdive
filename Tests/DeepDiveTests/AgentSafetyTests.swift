import Foundation
import Testing
@testable import deepdive

/// The agent's own rules, end to end: a scripted model asks for an action, and the fake desktop shows
/// whether it happened.
@Suite("Agent safety rules on a fake desktop")
struct AgentSafetyTests {
    private let desktop = FakeBackend()
    private let host = FakeHost()

    /// Runs one task in which the model calls `tool` once and then finishes. Returns what was done to the
    /// desktop and what the model was told about its call.
    private func run(_ tool: String, _ args: JSON, task: String = "do it", consent: ConsentGate? = nil) async throws -> (done: [String], told: String) {
        let server = try await MockServer([try toolReply(tool, args), try toolReply("finish", ["summary": "ok"])])
        defer { server.stop() }
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: server.baseURL, model: "m", vision: false, stream: false))
        let agent = Agent(client: client, policy: fakePolicy, host: host, backend: desktop)
        agent.consent = consent
        #expect(await agent.run(task: task) == .finished)
        #expect(desktop.actions.last == "ended")
        let second = try #require(server.requests.last)
        let bodyStart = try #require(second.range(of: "\r\n\r\n")).upperBound
        let sent = try #require(JSON.parse(String(second[bodyStart...])))
        let told = sent["messages"]?.array?.last { $0["role"]?.string == "tool" }?["content"]?.string
        return (desktop.actions.dropLast(), try #require(told))
    }

    @Test func aHarmlessClickGoesAhead() async throws {
        #expect(try await run("click", ["element_id": 1]).done == ["press 1"])
        #expect(host.asked.isEmpty)
    }

    @Test func aRiskyLabelAsksAndADeclineStopsIt() async throws {
        desktop.shown = [("AXButton", "Delete")]
        let (done, told) = try await run("click", ["element_id": 1])
        #expect(done.isEmpty)
        #expect(host.asked.count == 1)
        #expect(told.contains("declined"))
    }

    @Test func anApprovedRiskyClickGoesAhead() async throws {
        desktop.shown = [("AXButton", "Delete")]
        host.approve = true
        #expect(try await run("click", ["element_id": 1]).done == ["press 1"])
    }

    @Test func approvalDoesNotCarryOverToAnotherApp() async throws {
        desktop.shown = [("AXButton", "Delete")]
        host.approve = true
        host.whileAsking = { desktop.front = FakeBackend.safari }
        #expect(try await run("click", ["element_id": 1]).done.isEmpty)
    }

    @Test(arguments: ["click", "type_text", "press_keys", "scroll"])
    func nothingHappensInABlockedApp(_ tool: String) async throws {
        desktop.front = FakeBackend.terminal
        let (done, told) = try await run(tool, ["element_id": 1, "text": "ls", "keys": "cmd+a"])
        #expect(done.isEmpty)
        #expect(told.contains("Blocked"))
    }

    @Test(arguments: ["click", "type_text", "press_keys", "scroll"])
    func nothingHappensWhenTheAppChangedAfterTheSnapshot(_ tool: String) async throws {
        desktop.afterSnapshot = { desktop.front = FakeBackend.safari }
        #expect(try await run(tool, ["element_id": 1, "text": "hi", "keys": "cmd+a"]).done.isEmpty)
    }

    @Test func nothingHappensWhenThePageChangedAfterTheSnapshot() async throws {
        desktop.front = FakeBackend.safari
        desktop.pages = [URL(string: "https://example.com/a")!]
        desktop.afterSnapshot = { desktop.pages = [URL(string: "https://other.example/")!] }
        #expect(try await run("click", ["element_id": 1]).done.isEmpty)
    }

    @Test func aPageThatCanNoLongerBeReadStopsTheAction() async throws {
        desktop.front = FakeBackend.safari
        desktop.pages = [URL(string: "https://example.com/a")!]
        desktop.afterSnapshot = { desktop.pages = [] }
        #expect(try await run("click", ["element_id": 1]).done.isEmpty)
    }

    @Test func aMouseClickNeverLandsOnAnotherAppsWindow() async throws {
        desktop.pressWorks = false
        desktop.pointOwner = FakeBackend.terminal.pid
        let (done, told) = try await run("click", ["element_id": 1])
        #expect(done.isEmpty)
        #expect(told.contains("covered"))
    }

    @Test func aMenuItemIsJudgedByItsShortcutAndItsMenu() async throws {
        desktop.shown = [("AXMenuItem", "Harmless name")]
        desktop.menu = MenuItemInfo(shortcut: "cmd+delete")
        #expect(try await run("click", ["element_id": 1]).done.isEmpty)
        desktop.menu = MenuItemInfo(shortcut: nil, parentTitles: ["", "Open With"])
        desktop.actions = []
        #expect(try await run("click", ["element_id": 1]).done.isEmpty)
        #expect(host.asked.count == 2)
    }

    @Test func openingAFileInFinderAsks() async throws {
        desktop.front = FakeBackend.finder
        #expect(try await run("click", ["element_id": 1, "double": true]).done.isEmpty)
        #expect(host.asked.count == 1)
    }

    @Test func submittingAsksUnlessItIsASearchField() async throws {
        #expect(try await run("type_text", ["text": "a", "submit": true]).done.isEmpty)
        #expect(host.asked.count == 1)
        desktop.focused = ElementSummary(role: "AXTextField", subrole: "AXSearchField")
        desktop.actions = []
        #expect(try await run("type_text", ["text": "a", "submit": true]).done == ["type a", "return"])
        #expect(host.asked.count == 1)
    }

    @Test func typingStopsWhenAnotherAppComesToTheFront() async throws {
        desktop.focused = ElementSummary(role: "AXTextField", subrole: "AXSearchField")
        desktop.whileTyping = { desktop.front = FakeBackend.safari }
        #expect(try await run("type_text", ["text": "abc", "submit": true]).done == ["type a"])
    }

    @Test func returnIsNotPressedInAnotherApp() async throws {
        desktop.focused = ElementSummary(role: "AXTextField", subrole: "AXSearchField")
        desktop.whileTyping = { desktop.front = FakeBackend.safari }
        #expect(try await run("type_text", ["text": "a", "submit": true]).done == ["type a"])
    }

    @Test func aSiteTheUserDidNotNameAsksFirst() async throws {
        #expect(try await run("open_url", ["url": "https://evil.example/?q=secret"], task: "open github.com").done.isEmpty)
        #expect(host.asked.count == 1)
        desktop.actions = []
        #expect(try await run("open_url", ["url": "github.com"], task: "open github.com").done == ["open https://github.com"])
        #expect(host.asked.count == 1)
    }

    @Test func aBlockedAppIsNotOpened() async throws {
        #expect(try await run("open_app", ["name": "Terminal"]).done.isEmpty)
        #expect(try await run("open_app", ["name": "Safari"]).done.contains("launch Safari"))
    }

    @Test func anAppWithoutConsentIsNotOperatedOrOpened() async throws {
        let suite = "deepdive.tests.agent.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = ConsentGate(store: ConsentStore(defaults: defaults), ask: { _ in .deny })
        #expect(try await run("click", ["element_id": 1], consent: gate).done.isEmpty)
        desktop.actions = []
        #expect(try await run("open_app", ["name": "Safari"], consent: gate).done.isEmpty)
    }

    @Test func otherWindowsAreOnlyForFocusWindow() async throws {
        desktop.shown = [("AXWindow", "Second"), ("AXButton", "New Note")]
        #expect(try await run("click", ["element_id": 1]).done.isEmpty)
        desktop.actions = []
        #expect(try await run("focus_window", ["element_id": 2]).done.isEmpty)
        desktop.actions = []
        #expect(try await run("focus_window", ["element_id": 1]).done == ["raise 1"])
    }

    @Test func anIdThatIsNotInTheSnapshotDoesNothing() async throws {
        #expect(try await run("click", ["element_id": 99]).done.isEmpty)
    }
}
