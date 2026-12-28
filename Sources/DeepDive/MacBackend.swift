import AppKit
import ApplicationServices

/// The Mac: accessibility API for reading, CGEvent for input.
final class MacBackend: DesktopBackend {
    private let reader: ScreenReader
    private let input = InputController()
    private let settle = UISettle()

    init(policy: Policy) {
        reader = ScreenReader(policy: policy)
    }

    private func ax(_ element: ElementHandle) -> AXUIElement { element.raw as! AXUIElement }

    // MARK: - Who is in front

    func frontmostPID() -> pid_t? { ScreenReader.frontmostPID() }

    func activeApp() -> AppIdentity? { NSWorkspace.shared.frontmostApplication.map(Self.identity) }

    func app(pid: pid_t) -> AppIdentity? { NSRunningApplication(processIdentifier: pid).map(Self.identity) }

    private static func identity(_ app: NSRunningApplication) -> AppIdentity {
        AppIdentity(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName, url: app.bundleURL)
    }

    func pageURLs(pid: pid_t) -> [URL] { ScreenReader.topWebAreaURLs(pid: pid) }

    // MARK: - Reading

    var consent: ConsentGate? {
        get { reader.consent }
        set { reader.consent = newValue }
    }

    func snapshot() -> ScreenSnapshot { reader.snapshot() }
    var elements: [Int: UIElementInfo] { reader.elements }
    var windowFrame: CGRect? { reader.windowFrame }
    var lastPID: pid_t? { reader.lastPID }
    var lastPageKeys: Set<String>? { reader.lastPageKeys }

    func prepareToSettle() { settle.prepare() }
    func waitUntilSettled(_ timing: UISettle.Timing) async throws -> UISettle.Result { try await settle.wait(timing) }
    func stopWatching() { settle.detach() }

    var canCaptureScreen: Bool { CGPreflightScreenCaptureAccess() }
    func captureWindow(pid: pid_t) async throws -> Screenshot { try await Screenshot.captureWindow(pid: pid) }

    // MARK: - Elements

    private static func summary(_ el: AXUIElement) -> ElementSummary {
        let s = ScreenReader.summary(of: el)
        return ElementSummary(role: s.role, subrole: s.subrole, text: s.text)
    }

    func summary(of element: ElementHandle) -> ElementSummary { Self.summary(ax(element)) }

    func focusedElement(pid: pid_t) -> ElementSummary? { ScreenReader.focusedElement(pid: pid).map(Self.summary) }

    func element(at point: CGPoint) -> (summary: ElementSummary, pid: pid_t)? {
        ScreenReader.element(at: point).map { (Self.summary($0.0), $0.1) }
    }

    func frame(of element: ElementHandle) -> CGRect? { ScreenReader.currentFrame(of: ax(element)) }

    func menuItem(_ element: ElementHandle) -> MenuItemInfo {
        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var v: AnyObject?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        let item = ax(element)
        let shortcut = Agent.menuShortcut(
            char: attr(item, "AXMenuItemCmdChar") as? String,
            virtualKey: (attr(item, "AXMenuItemCmdVirtualKey") as? NSNumber)?.intValue,
            glyph: (attr(item, "AXMenuItemCmdGlyph") as? NSNumber)?.intValue,
            modifiers: (attr(item, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue)
        var titles: [String] = []
        var el = item
        for _ in 0..<8 {
            guard let parent = attr(el, kAXParentAttribute as String), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            let p = parent as! AXUIElement
            if let t = attr(p, kAXTitleAttribute as String) as? String { titles.append(t) }
            el = p
        }
        return MenuItemInfo(shortcut: shortcut, parentTitles: titles)
    }

    func press(_ element: ElementHandle) -> Bool {
        let el = ax(element)
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success,
              let actions = names as? [String], actions.contains(kAXPressAction)
        else { return false }
        return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    func openMenu(_ element: ElementHandle) -> Bool {
        // The app may answer only after its menu closes, so the press can time out although the menu
        // opened; a mouse click on top of that would close it again. Check whether it is open instead.
        let el = ax(element)
        AXUIElementSetMessagingTimeout(el, 0.5)
        return AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
            || ScreenReader.copyBool(el, kAXSelectedAttribute) == true
    }

    func focus(_ element: ElementHandle) -> Bool {
        AXUIElementSetAttributeValue(ax(element), kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
    }

    func isFocused(_ element: ElementHandle, pid: pid_t) -> Bool {
        ScreenReader.focusedElement(pid: pid).map { CFEqual($0, ax(element)) } ?? false
    }

    func value(of element: ElementHandle) -> String? { ScreenReader.copyString(ax(element), kAXValueAttribute) }

    func raise(window: ElementHandle) -> Bool { ScreenReader.raise(window: ax(window)) }

    // MARK: - Input

    func click(at point: CGPoint, double: Bool) { input.click(at: point, double: double) }

    func drag(along path: [CGPoint], drops: Bool, stillInFront: () -> Bool) throws {
        try input.drag(along: path, drops: drops, stillInFront: stillInFront)
    }

    func scroll(at point: CGPoint, dx: Int32, dy: Int32, steps: Int) throws {
        try input.scroll(at: point, dx: dx, dy: dy, steps: steps)
    }

    func type(_ text: String, stillInFront: () -> Bool) throws { try input.type(text, stillInFront: stillInFront) }
    func press(combo: String) throws { try input.press(combo: combo) }
    func pressReturn() { input.press(code: KeyMap.returnKey) }

    // MARK: - Apps and links

    func installedApp(named name: String) -> (url: URL, bundleID: String?)? {
        Policy.installedApp(named: name).map { ($0, Bundle(url: $0)?.bundleIdentifier) }
    }

    func launch(_ app: URL, name: String) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = [app.path]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        // `open` usually returns at once; wait for it without blocking, and give up if the task is stopped.
        let exited = LockedFlag()
        p.terminationHandler = { _ in exited.set() }
        try p.run()
        while !exited.isSet {
            if Task.isCancelled {
                p.terminate()
                throw CancellationError()
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw ToolError("Could not open app '\(name)'. \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    func taskEnded() { reader.restoreAccessibilityFlags() }
}
