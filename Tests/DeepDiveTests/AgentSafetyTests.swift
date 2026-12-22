import CoreGraphics
import Foundation
import Testing
@testable import deepdive

private let policy = Policy(
    blockedBundleIDs: ["com.apple.Terminal"], blockedBundlePrefixes: [], blockedNameWords: ["terminal"], blockedDomains: [])

/// A desktop that exists only in memory. It records what the agent does to it.
private final class FakeBackend: DesktopBackend {
    static let notes = AppIdentity(pid: 900_001, bundleID: "com.apple.Notes", name: "Notes")
    static let safari = AppIdentity(pid: 900_002, bundleID: "com.apple.Safari", name: "Safari")
    static let terminal = AppIdentity(pid: 900_003, bundleID: "com.apple.Terminal", name: "Terminal")
    static let finder = AppIdentity(pid: 900_004, bundleID: "com.apple.finder", name: "Finder")

    var front = notes
    var pages: [URL] = []
    var focused = ElementSummary(role: "AXTextArea")
    /// App that owns whatever lies at a clicked point; nil means the app in front.
    var pointOwner: pid_t?
    var menu = MenuItemInfo()
    var pressWorks = true
    var actions: [String] = []
    /// Runs after each snapshot: what changes on the desktop while the model thinks.
    var afterSnapshot: (() -> Void)?
    /// Runs after each typed character.
    var whileTyping: (() -> Void)?

    var consent: ConsentGate?
    private(set) var elements: [Int: UIElementInfo] = [:]
    private(set) var lastPID: pid_t?
    private(set) var lastPageKeys: Set<String>?
    var windowFrame: CGRect? { CGRect(x: 0, y: 0, width: 800, height: 600) }
    var shown: [(role: String, label: String)] = [("AXButton", "New Note")]

    func frontmostPID() -> pid_t? { front.pid }
    func activeApp() -> AppIdentity? { front }
    func app(pid: pid_t) -> AppIdentity? { [Self.notes, Self.safari, Self.terminal, Self.finder].first { $0.pid == pid } }
    func pageURLs(pid: pid_t) -> [URL] { pages }

    func snapshot() -> ScreenSnapshot {
        lastPID = front.pid
        lastPageKeys = pages.isEmpty ? nil : Set(pages.map(Policy.pageKey))
        elements = [:]
        for (i, e) in shown.enumerated() {
            elements[i + 1] = UIElementInfo(id: i + 1, pid: front.pid, element: ElementHandle(raw: NSNumber(value: i + 1)), role: e.role,
                                            label: e.label, frame: CGRect(x: 10, y: 10, width: 20, height: 20), display: "[\(i + 1)] \(e.label)")
        }
        afterSnapshot?()
        return ScreenSnapshot(text: "Frontmost app", pid: lastPID, blockedReason: nil)
    }

    func prepareToSettle() {}
    func waitUntilSettled(_ timing: UISettle.Timing) async throws -> UISettle.Result {
        .init(seconds: 0, changes: 0, settled: true, observed: true)
    }
    func stopWatching() {}
    var canCaptureScreen: Bool { false }
    func captureWindow(pid: pid_t) async throws -> Screenshot { throw ToolError("no screen") }

    private func id(_ e: ElementHandle) -> String { "\(e.raw)" }
    func summary(of element: ElementHandle) -> ElementSummary { focused }
    func focusedElement(pid: pid_t) -> ElementSummary? { focused }
    func element(at point: CGPoint) -> (summary: ElementSummary, pid: pid_t)? { (ElementSummary(), pointOwner ?? front.pid) }
    func frame(of element: ElementHandle) -> CGRect? { nil }
    func menuItem(_ element: ElementHandle) -> MenuItemInfo { menu }
    func press(_ element: ElementHandle) -> Bool { if pressWorks { actions.append("press \(id(element))") }; return pressWorks }
    func openMenu(_ element: ElementHandle) -> Bool { actions.append("menu \(id(element))"); return true }
    func focus(_ element: ElementHandle) -> Bool { actions.append("focus \(id(element))"); return true }
    func raise(window: ElementHandle) -> Bool { actions.append("raise \(id(window))"); return true }

    func click(at point: CGPoint, double: Bool) { actions.append("click") }
    func scroll(at point: CGPoint, dx: Int32, dy: Int32, steps: Int) throws { actions.append("scroll") }
    func type(_ text: String, stillInFront: () -> Bool) throws {
        for c in text {
            guard stillInFront() else { throw ToolError("Another app came to the front while typing; stopped typing.") }
            actions.append("type \(c)")
            whileTyping?()
        }
    }
    func press(combo: String) throws { actions.append("keys \(combo)") }
    func pressReturn() { actions.append("return") }

    func installedApp(named name: String) -> (url: URL, bundleID: String?)? {
        name == "Terminal" ? (URL(fileURLWithPath: "/Terminal.app"), "com.apple.Terminal")
            : (URL(fileURLWithPath: "/Safari.app"), "com.apple.Safari")
    }
    func launch(_ app: URL, name: String) async throws { actions.append("launch \(name)"); front = Self.safari }
    func open(_ url: URL) -> Bool { actions.append("open \(url.absoluteString)"); return true }
    func taskEnded() { actions.append("ended") }
}

private final class FakeHost: AgentHost {
    var approve = false
    var asked: [String] = []
    var whileAsking: (() -> Void)?
    func log(_ kind: LogKind, _ text: String) {}
    func showThought(_ text: String) {}
    func confirm(_ what: String) async -> Bool { asked.append(what); whileAsking?(); return approve }
    func ask(_ question: String) async -> String? { nil }
}

/// The agent's own rules, end to end: a scripted model asks for an action, and the fake desktop shows
/// whether it happened.
@Suite("Agent safety rules on a fake desktop")
struct AgentSafetyTests {
    private let desktop = FakeBackend()
    private let host = FakeHost()

    /// Runs one task in which the model calls `tool` once and then finishes. Returns what was done to the
    /// desktop and what the model was told about its call.
    private func run(_ tool: String, _ args: JSON, task: String = "do it", consent: ConsentGate? = nil) async throws -> (done: [String], told: String) {
        func reply(_ name: String, _ args: JSON) throws -> MockServer.Response {
            let argText = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
            let body: JSON = ["choices": [["message": ["role": "assistant", "content": .null, "tool_calls": [
                ["id": "c1", "type": "function", "function": ["name": .string(name), "arguments": .string(argText)]],
            ]]]]]
            return .init(contentType: "application/json", chunks: [String(decoding: try JSONEncoder().encode(body), as: UTF8.self)])
        }
        let server = try await MockServer([try reply(tool, args), try reply("finish", ["summary": "ok"])])
        defer { server.stop() }
        let client = LLMClient(config: LLMConfig(apiKey: "k", baseURL: server.baseURL, model: "m", vision: false, stream: false))
        let agent = Agent(client: client, policy: policy, host: host, backend: desktop)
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
