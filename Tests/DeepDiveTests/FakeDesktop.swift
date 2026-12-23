import CoreGraphics
import Foundation
@testable import deepdive

let fakePolicy = Policy(
    blockedBundleIDs: ["com.apple.Terminal"], blockedBundlePrefixes: [], blockedNameWords: ["terminal"], blockedDomains: [])

/// A desktop that exists only in memory. It records what the agent does to it.
final class FakeBackend: DesktopBackend {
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
    /// Labels of the menu items that have a check mark.
    var marked: Set<String> = []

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
                                            label: e.label, frame: CGRect(x: 10, y: 10, width: 20, height: 20), display: "[\(i + 1)] \(e.label)",
                                            isMarked: marked.contains(e.label))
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

final class FakeHost: AgentHost {
    var approve = false
    var asked: [String] = []
    var whileAsking: (() -> Void)?
    func log(_ kind: LogKind, _ text: String) {}
    func showThought(_ text: String) {}
    func confirm(_ what: String) async -> Bool { asked.append(what); whileAsking?(); return approve }
    func ask(_ question: String) async -> String? { nil }
}

/// A scripted model reply that calls one tool.
func toolReply(_ name: String, _ args: JSON) throws -> MockServer.Response {
    let argText = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
    let body: JSON = ["choices": [["message": ["role": "assistant", "content": .null, "tool_calls": [
        ["id": "c1", "type": "function", "function": ["name": .string(name), "arguments": .string(argText)]],
    ]]]]]
    return .init(contentType: "application/json", chunks: [String(decoding: try JSONEncoder().encode(body), as: UTF8.self)])
}
