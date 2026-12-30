import CoreGraphics
import Foundation

/// An element or window of the platform's accessibility API. Only the backend that made it looks inside.
struct ElementHandle {
    let raw: AnyObject
}

/// A running app.
struct AppIdentity: Equatable {
    let pid: pid_t
    var bundleID: String?
    var name: String?
    var url: URL?
}

/// What an element is and shows, for the safety checks.
struct ElementSummary: Equatable {
    var role = ""
    var subrole = ""
    var text = ""
}

/// What a menu item does: its shortcut as `press(combo:)` takes it ("cmd+delete"), and the titles of the
/// menus it is in, innermost first.
struct MenuItemInfo: Equatable {
    var shortcut: String?
    var parentTitles: [String] = []
}

/// Everything the agent needs from the desktop it operates (#21). `MacBackend` is the only real one.
///
/// A backend *does* things; it never decides whether they may be done. The blocklist check before each
/// action, the re-check of app and page, risky-action detection and confirmations are the agent's.
/// One duty is the backend's: `snapshot()` must return no content of an app or page that the policy
/// blocks or the user has not allowed (`consent`).
protocol DesktopBackend: AnyObject {
    // Who is in front
    /// The app that has keyboard focus: the one input goes to.
    func frontmostPID() -> pid_t?
    /// The app the system calls active. Usually the same one, but it can lag behind.
    func activeApp() -> AppIdentity?
    func app(pid: pid_t) -> AppIdentity?
    /// Pages open in the app's window now, for the re-check before an action.
    func pageURLs(pid: pid_t) -> [URL]

    // Reading
    var consent: ConsentGate? { get set }
    func snapshot() -> ScreenSnapshot
    /// The rest describes the latest snapshot.
    var elements: [Int: UIElementInfo] { get }
    var windowFrame: CGRect? { get }
    var lastPID: pid_t? { get }
    /// Nil when the window has no web content.
    var lastPageKeys: Set<String>? { get }

    /// Starts watching for changes, before the actions that cause them.
    func prepareToSettle()
    func waitUntilSettled(_ timing: UISettle.Timing) async throws -> UISettle.Result
    func stopWatching()

    var canCaptureScreen: Bool { get }
    func captureWindow(pid: pid_t) async throws -> Screenshot

    // Elements
    func summary(of element: ElementHandle) -> ElementSummary
    func focusedElement(pid: pid_t) -> ElementSummary?
    /// The topmost element at a point of the screen and the app that owns it.
    func element(at point: CGPoint) -> (summary: ElementSummary, pid: pid_t)?
    func frame(of element: ElementHandle) -> CGRect?
    func menuItem(_ element: ElementHandle) -> MenuItemInfo
    /// These return false when the element cannot do it; the agent then falls back to the mouse.
    func press(_ element: ElementHandle) -> Bool
    func openMenu(_ element: ElementHandle) -> Bool
    func focus(_ element: ElementHandle) -> Bool
    /// Whether this very element has the keyboard focus.
    func isFocused(_ element: ElementHandle, pid: pid_t) -> Bool
    /// The text a field shows now; nil when it can't be read. Never called for password fields.
    func value(of element: ElementHandle) -> String?
    func raise(window: ElementHandle) -> Bool

    // Raw input, to whatever is in front
    func click(at point: CGPoint, double: Bool)
    /// Must release the mouse button whatever happens, and throw if the task was stopped or `stillInFront` says no.
    func drag(along path: [CGPoint], drops: Bool, stillInFront: () -> Bool) throws
    func scroll(at point: CGPoint, dx: Int32, dy: Int32, steps: Int) throws
    /// Must ask `stillInFront` before every piece of text and throw once it says no.
    func type(_ text: String, stillInFront: () -> Bool) throws
    func press(combo: String) throws
    func pressReturn()

    // Apps and links
    func installedApp(named name: String) -> (url: URL, bundleID: String?)?
    /// Starts the app or brings it to the front; returns once the system has taken the request.
    func launch(_ app: URL, name: String) async throws
    func open(_ url: URL) -> Bool

    /// The task ended: undo anything switched on in apps for reading them.
    func taskEnded()
}
