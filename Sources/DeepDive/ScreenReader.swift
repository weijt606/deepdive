import AppKit
import ApplicationServices

struct UIElementInfo {
    let id: Int
    let pid: pid_t
    let element: ElementHandle
    let role: String
    let label: String
    let frame: CGRect
    let display: String
    /// A menu item with a check mark, also when it is on for only part of the selection.
    var isMarked = false
    var isDisabled: Bool { display.hasSuffix(" (disabled)") }
}

/// Turns the frontmost window's accessibility tree into a compact numbered list the model can act on.
struct ScreenSnapshot {
    let text: String
    let pid: pid_t?
    let blockedReason: String?
    /// Accessibility was just switched on for a Chromium or Electron app and the tree came back nearly
    /// empty: wait for the interface to settle and read again once.
    var retryAfterEnabling = false
}

final class ScreenReader {
    let policy: Policy
    /// Per-app consent: an app the user has not allowed is shown as blocked (see Consent.swift).
    var consent: ConsentGate?
    private(set) var elements: [Int: UIElementInfo] = [:]
    private(set) var windowFrame: CGRect?
    /// App and web page URL of the latest snapshot.
    private(set) var lastPID: pid_t?
    private(set) var lastURL: URL?
    /// Pages shown by the top-level web areas at snapshot time (see `topWebAreaURLs`); nil when the window has no web content.
    private(set) var lastPageKeys: Set<String>?
    private var webURLs: [URL] = []

    init(policy: Policy) {
        self.policy = policy
    }

    var budget = SnapshotBudget()

    private var lines: [String] = []
    private var nextID = 1
    private var visited = 0
    private var started = Date()
    private var stop: SnapshotBudget.Stop?
    private var truncated: Bool { stop != nil }
    /// Line limit for the subtree being read (lower inside a floating panel).
    private var lineLimit: Int?
    private var clip: CGRect?

    /// Apps for which accessibility was already switched on in this task, and those where DeepDive
    /// turned `AXEnhancedUserInterface` on (switched off again by `restoreAccessibilityFlags`).
    private var preparedPIDs: Set<pid_t> = []
    private var enhancedPIDs: Set<pid_t> = []

    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXValueAttribute,
        kAXDescriptionAttribute, "AXPlaceholderValue", kAXPositionAttribute, kAXSizeAttribute,
        kAXEnabledAttribute, kAXFocusedAttribute, kAXChildrenAttribute, kAXMenuItemMarkCharAttribute,
    ] as CFArray

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXLink", "AXMenuItem", "AXMenuButton",
        "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXComboBox", "AXSlider",
        "AXIncrementor", "AXDisclosureTriangle", "AXColorWell", "AXDateField", "AXTab",
    ]

    /// Roles whose children are not listed when the element itself already has a label.
    private static let leafWhenLabeled: Set<String> = ["AXButton", "AXLink", "AXMenuButton", "AXPopUpButton"]
    /// Roles whose children are never listed.
    private static let leafRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSlider"]
    /// Window chrome that holds nothing to read or act on; skipped with its whole subtree.
    private static let skippedRoles: Set<String> = ["AXScrollBar", "AXGrowArea"]

    // MARK: - Frontmost app

    static func frontmostAppElement() -> (AXUIElement, pid_t)? {
        let system = AXUIElementCreateSystemWide()
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
           let v = value, CFGetTypeID(v) == AXUIElementGetTypeID()
        {
            let app = v as! AXUIElement
            var pid: pid_t = 0
            AXUIElementGetPid(app, &pid)
            return (app, pid)
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            let pid = front.processIdentifier
            return (AXUIElementCreateApplication(pid), pid)
        }
        return nil
    }

    static func frontmostPID() -> pid_t? { frontmostAppElement()?.1 }

    // MARK: - Snapshot

    func snapshot() -> ScreenSnapshot {
        elements.removeAll()
        lines.removeAll()
        nextID = 1
        visited = 0
        stop = nil
        lineLimit = nil
        windowFrame = nil
        lastPID = nil
        lastURL = nil
        lastPageKeys = nil
        webURLs = []
        started = Date()

        guard let (app, pid) = Self.frontmostAppElement() else {
            return ScreenSnapshot(text: L("(The frontmost app could not be determined)", "(无法获取最前方的应用)"), pid: nil, blockedReason: nil)
        }
        lastPID = pid
        let running = NSRunningApplication(processIdentifier: pid)
        let appName = running?.localizedName ?? L("Unknown app", "未知应用")
        let others = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != pid }
            .compactMap(\.localizedName)
        let othersLine = others.isEmpty ? "" : "\nOther running apps: " + others.prefix(25).joined(separator: ", ")

        if let reason = pid == getpid() ? L("DeepDive's own window is in front", "DeepDive 自己的窗口在最前面")
            : policy.appBlockReason(bundleID: running?.bundleIdentifier, name: appName)
            ?? consent?.blockReason(bundleID: running?.bundleIdentifier, name: running?.localizedName, policy: policy)
        {
            return blocked(reason, appName: appName, pid: pid, others: othersLine)
        }

        AXUIElementSetMessagingTimeout(app, 1.0)
        let isWebApp = WebApps.wantsEnhancedUI(bundleID: running?.bundleIdentifier, bundleURL: running?.bundleURL)
        let justEnabled = enableAccessibility(app, pid: pid, webApp: isWebApp)

        var header = "Frontmost app: \(appName)"

        // The menu bar: top-level menus only, one line. A menu opened from it is read in full below.
        let (menuLine, openMenus) = readMenuBar(app)

        // Open context menus and popovers live under the application, not the window.
        if let appAttrs = fetch(app) {
            for child in appAttrs.children where Self.copyString(child, kAXRoleAttribute) == "AXMenu" {
                clip = nil
                visit(child, depth: 0, parentText: nil)
            }
        }
        for menu in openMenus {
            clip = nil
            visit(menu, depth: 0, parentText: nil)
        }

        let focused = Self.copyElement(app, kAXFocusedWindowAttribute) ?? Self.copyElement(app, kAXMainWindowAttribute)
        let allWindows = Self.copyElements(app, kAXWindowsAttribute)
        var otherWindows: [AXUIElement] = []
        var panels: [AXUIElement] = []
        for w in allWindows {
            if let focused, CFEqual(w, focused) { continue }
            let subrole = Self.copyString(w, kAXSubroleAttribute)
            let minimized = Self.copyBool(w, kAXMinimizedAttribute) ?? false
            guard let f = Self.frame(of: w), f.width >= 40, f.height >= 20 else { continue }
            if SnapshotFormat.isPanel(subrole: subrole), !minimized, panels.count < 3 {
                panels.append(w)
            } else {
                otherWindows.append(w)
            }
        }

        // Floating panels and dialogs of the same app (inspectors, Fonts, Find) are small: read them
        // first, each with its own line limit, so a large main window cannot crowd them out.
        for panel in panels where !truncated {
            let title = Self.copyString(panel, kAXTitleAttribute) ?? ""
            lines.append("Panel \"\(Self.truncate(Self.clean(title), 60))\":")
            lineLimit = lines.count + budget.maxPanelLines
            clip = Self.frame(of: panel)
            visit(panel, depth: 0, parentText: nil)
            if stop == .lines, lines.count < budget.maxLines {
                lines.append("... (more in this panel omitted)")
                stop = nil
            }
            lineLimit = nil
        }
        if !panels.isEmpty, !truncated { lines.append("Window:") }

        if let window = focused {
            let title = Self.copyString(window, kAXTitleAttribute) ?? ""
            header += " | Window: \"\(Self.truncate(title, 80))\""
            windowFrame = Self.frame(of: window)
            clip = windowFrame
            visit(window, depth: 0, parentText: nil)
        } else {
            header += " | (no open window)"
        }

        // Check every web page in the window. The top-level ones are looked up with the same function the
        // agent uses before each action, so the two always agree; a truncated walk may not have reached them.
        let sawWebContent = !webURLs.isEmpty
        if !webURLs.isEmpty || truncated {
            let top = Self.topWebAreaURLs(pid: pid)
            webURLs += top
            lastPageKeys = Set(top.map(Policy.pageKey))
            if lastURL == nil { lastURL = top.first }
        }
        for url in webURLs {
            if let reason = policy.urlBlockReason(url) {
                return blocked(reason, appName: appName, pid: pid, others: othersLine)
            }
        }
        if let url = lastURL { header += "\nPage URL: \(Self.truncate(url.absoluteString, 150))" }

        // Other windows are listed by title only. In a browser a title can name a blocked site, so those
        // windows are checked too (briefly) and shown without title or id.
        let checkPages = sawWebContent || isWebApp || Self.isSafari(running?.bundleIdentifier)
        let windowsLine = SnapshotFormat.windowsLine(listWindows(otherWindows, pid: pid, checkPages: checkPages))

        var out = header + othersLine
        if let menuLine { out += "\n" + menuLine }
        if let windowsLine { out += "\n" + windowsLine }
        out += "\nElements:\n"
        out += lines.isEmpty ? "(no accessible elements found; consider using screenshot)\n" : lines.joined(separator: "\n") + "\n"
        if let note = budget.note(stop) { out += note + "\n" }
        var snap = ScreenSnapshot(text: Policy.redact(out), pid: pid, blockedReason: nil)
        snap.retryAfterEnabling = isWebApp && WebApps.shouldRetry(justEnabled: justEnabled, elementCount: lines.count)
        return snap
    }

    // MARK: - Accessibility for web apps

    /// Asks the app to expose its full accessibility tree. Returns true the first time this is done for a
    /// Chromium or Electron app in this task, when its tree may still be filling in.
    private func enableAccessibility(_ app: AXUIElement, pid: pid_t, webApp: Bool) -> Bool {
        // Makes Chrome/Electron apps expose their full accessibility tree; other apps ignore it.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard webApp, !preparedPIDs.contains(pid) else { return false }
        preparedPIDs.insert(pid)
        if Self.copyBool(app, "AXEnhancedUserInterface") != true,
           AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
        {
            enhancedPIDs.insert(pid)
        }
        return true
    }

    /// Switches `AXEnhancedUserInterface` off again where DeepDive turned it on, so window animations
    /// and window managers behave normally once a task is over.
    func restoreAccessibilityFlags() {
        for pid in enhancedPIDs where NSRunningApplication(processIdentifier: pid) != nil {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        }
        enhancedPIDs.removeAll()
        preparedPIDs.removeAll()
    }

    private static func isSafari(_ bundleID: String?) -> Bool {
        (bundleID ?? "").hasPrefix("com.apple.Safari")
    }

    // MARK: - Menu bar and windows

    /// Gives each top-level menu an id and returns the menu bar line, plus the menus that are open now.
    private func readMenuBar(_ app: AXUIElement) -> (String?, [AXUIElement]) {
        guard let bar = Self.copyElement(app, kAXMenuBarAttribute) else { return (nil, []) }
        let items = Self.copyElements(bar, kAXChildrenAttribute)
        let titles = items.map { Self.copyString($0, kAXTitleAttribute) ?? "" }
        var entries: [SnapshotFormat.MenuEntry] = []
        var open: [AXUIElement] = []
        for i in SnapshotFormat.menuIndices(titles: titles) {
            let item = items[i]
            let isOpen = Self.copyBool(item, kAXSelectedAttribute) ?? false
            // History and bookmark menus list page titles, blocked sites included: their items are not read.
            if isOpen, !SnapshotFormat.isPrivateMenu(titles[i]) {
                open += Self.copyElements(item, kAXChildrenAttribute).filter { Self.copyString($0, kAXRoleAttribute) == "AXMenu" }
            }
            guard let frame = Self.frame(of: item) else { continue }
            let id = nextID
            nextID += 1
            let title = Self.clean(titles[i])
            elements[id] = UIElementInfo(
                id: id, pid: lastPID ?? 0, element: ElementHandle(raw: item), role: "AXMenuBarItem", label: title, frame: frame,
                display: "[\(id)] MenuBarItem \"\(Self.truncate(title, 40))\"")
            entries.append(.init(id: id, title: title, open: isOpen))
        }
        return (SnapshotFormat.menuBarLine(entries), open)
    }

    /// Gives each of the app's other windows an id (for `focus_window`). With `checkPages`, a window
    /// showing a blocked site gets neither title nor id.
    private func listWindows(_ windows: [AXUIElement], pid: pid_t, checkPages: Bool) -> [SnapshotFormat.WindowEntry] {
        var out: [SnapshotFormat.WindowEntry] = []
        let pageDeadline = Date().addingTimeInterval(0.6)
        for (index, w) in windows.enumerated() {
            if index >= SnapshotFormat.maxWindows {
                // Counted for "+N more" but not given ids.
                out.append(.init(id: nil, title: ""))
                continue
            }
            let title = Self.copyString(w, kAXTitleAttribute) ?? ""
            let minimized = Self.copyBool(w, kAXMinimizedAttribute) ?? false
            let kind = SnapshotFormat.windowKind(subrole: Self.copyString(w, kAXSubroleAttribute), minimized: minimized)
            if checkPages, !minimized {
                let remaining = pageDeadline.timeIntervalSinceNow
                let scan = remaining > 0
                    ? Self.webAreaScan(under: w, seconds: min(remaining, 0.2), maxNodes: 1500) : (urls: [], complete: false)
                if scan.urls.contains(where: { policy.urlBlockReason($0) != nil }) {
                    out.append(.init(id: nil, title: "", hidden: true))
                    continue
                }
                // Fail closed: a window whose pages could not all be checked shows neither title nor id.
                if !scan.complete {
                    out.append(.init(id: nil, title: "", unchecked: true))
                    continue
                }
            }
            let id = nextID
            nextID += 1
            let frame = Self.frame(of: w) ?? .zero
            elements[id] = UIElementInfo(
                id: id, pid: pid, element: ElementHandle(raw: w), role: "AXWindow", label: Self.clean(title), frame: frame,
                display: "[\(id)] Window \"\(Self.truncate(Self.clean(title), 60))\"")
            out.append(.init(id: id, title: title, kind: kind))
        }
        return out
    }

    /// Brings one of the frontmost app's windows to the front and gives it focus.
    static func raise(window: AXUIElement) -> Bool {
        if copyBool(window, kAXMinimizedAttribute) == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        let raised = AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
        let main = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue) == .success
        AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return raised || main
    }

    private func blocked(_ reason: String, appName: String, pid: pid_t, others: String) -> ScreenSnapshot {
        elements.removeAll()
        lines.removeAll()
        let text = """
        Frontmost app: \(appName)
        BLOCKED: \(reason). Its content is hidden from you and you may not operate it. \
        Switch to a different app with open_app, or call finish and tell the user this task needs an app or site you are not allowed to use.\(others)
        """
        return ScreenSnapshot(text: text, pid: pid, blockedReason: reason)
    }

    // MARK: - Traversal

    struct Attrs {
        var role = ""
        var subrole: String?
        var title: String?
        var value: AnyObject?
        var desc: String?
        var placeholder: String?
        var frame: CGRect?
        var enabled = true
        var focused = false
        var children: [AXUIElement] = []
        /// The character in front of a menu item, such as ✓.
        var mark: String?
    }

    private func fetch(_ el: AXUIElement) -> Attrs? {
        var ref: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, Self.attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &ref) == .success,
              let vals = ref as? [AnyObject], vals.count == 12
        else { return nil }
        var a = Attrs()
        a.role = Self.asString(vals[0]) ?? ""
        a.subrole = Self.asString(vals[1])
        a.title = Self.asString(vals[2])
        a.value = Self.isAXError(vals[3]) ? nil : vals[3]
        a.desc = Self.asString(vals[4])
        a.placeholder = Self.asString(vals[5])
        if let p = Self.asPoint(vals[6]), let s = Self.asSize(vals[7]) { a.frame = CGRect(origin: p, size: s) }
        a.enabled = (vals[8] as? Bool) ?? true
        a.focused = (vals[9] as? Bool) ?? false
        a.children = (vals[10] as? [AXUIElement]) ?? []
        a.mark = Self.asString(vals[11])
        return a
    }

    private func visit(_ el: AXUIElement, depth: Int, parentText: String?) {
        if let reason = budget.stop(lines: lines.count, lineLimit: lineLimit, nodes: visited,
                                    elapsed: Date().timeIntervalSince(started))
        {
            stop = reason
            return
        }
        guard depth < 64, let a = fetch(el) else { return }
        visited += 1
        if Self.skippedRoles.contains(a.role) { return }

        // Skip subtrees scrolled out of the visible window area.
        if let f = a.frame, f.width > 0, f.height > 0, let clip, !f.intersects(clip) { return }

        let outerClip = clip
        defer { clip = outerClip }
        if a.role == "AXWebArea" {
            // Every web area is checked against the blocklist, iframes included.
            var value: AnyObject?
            if AXUIElementCopyAttributeValue(el, "AXURL" as CFString, &value) == .success, let url = value as? URL {
                webURLs.append(url)
                if lastURL == nil { lastURL = url }
            }
            // Inside a page, only what is in the page's viewport is visible.
            clip = SnapshotFormat.clip(clip, entering: a.frame)
        }

        let label = Self.clean(a.title ?? a.desc ?? "")
        var passText = label.isEmpty ? parentText : label

        if let line = Self.describe(a, label: label, parentText: parentText), let frame = a.frame {
            let id = nextID
            nextID += 1
            let text = a.role == "AXStaticText" ? Self.clean(Self.valueString(a.value) ?? label) : label
            elements[id] = UIElementInfo(
                id: id, pid: lastPID ?? 0, element: ElementHandle(raw: el), role: a.role, label: text, frame: frame, display: "[\(id)] \(line)",
                isMarked: a.role == "AXMenuItem" && !SnapshotFormat.menuMark(a.mark).isEmpty)
            lines.append("[\(id)] \(line)")
            if !text.isEmpty { passText = text }
        }

        if Self.leafRoles.contains(a.role) { return }
        if Self.leafWhenLabeled.contains(a.role), !label.isEmpty { return }
        for child in a.children {
            visit(child, depth: depth + 1, parentText: passText)
            if truncated { return }
        }
    }

    static func describe(_ a: Attrs, label: String, parentText: String?) -> String? {
        guard let f = a.frame, f.width >= 1, f.height >= 1 else { return nil }
        let role = a.role
        let kind: String

        switch role {
        case "AXStaticText":
            let text = Self.clean(Self.valueString(a.value) ?? label)
            guard !text.isEmpty, text != parentText else { return nil }
            return "Text \"\(Self.truncate(text, 120))\""
        case "AXImage":
            guard !label.isEmpty, label != parentText else { return nil }
            kind = "Image"
        case "AXHeading":
            guard !label.isEmpty else { return nil }
            kind = "Heading"
        case "AXMenuItem":
            guard !label.isEmpty else { return nil }  // separators
            kind = "MenuItem"
        default:
            guard Self.interactiveRoles.contains(role) else { return nil }
            kind = Self.shortRole(role, subrole: a.subrole)
        }

        var s = kind
        if !label.isEmpty { s += " \"\(Self.truncate(label, 80))\"" }

        let isSecure = a.subrole == "AXSecureTextField"
        if role == "AXCheckBox" || role == "AXRadioButton" {
            if let n = a.value as? NSNumber { s += n.intValue != 0 ? " (checked)" : " (unchecked)" }
        } else if !isSecure, let v = Self.valueString(a.value).map(Self.clean), !v.isEmpty, v != label {
            s += " value=\"\(Self.truncate(v, 150))\""
        } else if let ph = a.placeholder, !ph.isEmpty {
            s += " placeholder=\"\(Self.truncate(Self.clean(ph), 60))\""
        }
        if role == "AXMenuItem" { s += SnapshotFormat.menuMark(a.mark) }
        if a.focused { s += " (focused)" }
        if !a.enabled { s += " (disabled)" }
        return s
    }

    // MARK: - Helpers

    static func shortRole(_ role: String, subrole: String?) -> String {
        switch subrole {
        case "AXSearchField": return "SearchField"
        case "AXSecureTextField": return "PasswordField"
        case "AXTabButton": return "Tab"
        case "AXSwitch": return "Switch"
        default: break
        }
        return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }

    static func currentFrame(of el: AXUIElement) -> CGRect? { frame(of: el) }

    /// URLs of the top-level web areas in the app's focused window (not iframes inside them).
    /// Breadth-first with a node and time budget; never descends into page content, so it stays fast.
    static func topWebAreaURLs(pid: pid_t) -> [URL] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = copyElement(app, kAXFocusedWindowAttribute) ?? copyElement(app, kAXMainWindowAttribute) else {
            return []
        }
        return webAreaURLs(under: window, seconds: 0.8, maxNodes: 4000)
    }

    /// URLs of the top-level web areas below an element (a window). Same rules as `topWebAreaURLs`.
    static func webAreaURLs(under root: AXUIElement, seconds: TimeInterval, maxNodes: Int) -> [URL] {
        webAreaScan(under: root, seconds: seconds, maxNodes: maxNodes).urls
    }

    /// Like `webAreaURLs`, and says whether the whole tree was walked within the budget.
    static func webAreaScan(under root: AXUIElement, seconds: TimeInterval, maxNodes: Int) -> (urls: [URL], complete: Bool) {
        var urls: [URL] = []
        var queue = [root]
        var index = 0
        let deadline = Date().addingTimeInterval(seconds)
        while index < queue.count, index < maxNodes, Date() < deadline {
            let el = queue[index]
            index += 1
            if copyString(el, kAXRoleAttribute) == "AXWebArea" {
                var value: AnyObject?
                if AXUIElementCopyAttributeValue(el, "AXURL" as CFString, &value) == .success, let url = value as? URL {
                    urls.append(url)
                }
                continue
            }
            queue.append(contentsOf: copyElements(el, kAXChildrenAttribute))
        }
        return (urls, index >= queue.count)
    }

    /// The element that has keyboard focus in the app.
    static func focusedElement(pid: pid_t) -> AXUIElement? {
        copyElement(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute)
    }

    /// The topmost accessibility element at a screen point, and the pid of the app that owns it.
    static func element(at point: CGPoint) -> (AXUIElement, pid_t)? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              let hit
        else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        // DeepDive's status bar lets clicks through but can still answer here. What counts is the window that a
        // click would reach: if that is DeepDive's too (a dialog, the quick panel), the point stays covered.
        if pid == getpid(), let owner = clickOwner(at: point), owner != pid {
            var below: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(owner), Float(point.x), Float(point.y), &below) == .success,
                  let below
            else { return nil }
            return (below, owner)
        }
        return (hit, pid)
    }

    /// The app whose window would receive a mouse click at a screen point (origin at the top left).
    static func clickOwner(at point: CGPoint) -> pid_t? {
        let find: @MainActor () -> Int = {
            guard let primary = NSScreen.screens.first else { return 0 }
            return NSWindow.windowNumber(at: NSPoint(x: point.x, y: primary.frame.maxY - point.y), belowWindowWithWindowNumber: 0)
        }
        let number = Thread.isMainThread
            ? MainActor.assumeIsolated { find() }
            : DispatchQueue.main.sync { MainActor.assumeIsolated { find() } }
        guard number > 0,
              let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]]
        else { return nil }
        return (info.first?[kCGWindowOwnerPID as String] as? Int).map(pid_t.init)
    }

    /// Role, subrole and all the human-readable text of an element (title, description, placeholder, help).
    static func summary(of el: AXUIElement) -> (role: String, subrole: String, text: String) {
        let role = copyString(el, kAXRoleAttribute) ?? ""
        let subrole = copyString(el, kAXSubroleAttribute) ?? ""
        let text = [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute]
            .compactMap { copyString(el, $0) }
            .joined(separator: " ")
        return (role, subrole, text)
    }

    static func frame(of el: AXUIElement) -> CGRect? {
        var pos: AnyObject?
        var size: AnyObject?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let p = pos.flatMap(asPoint), let s = size.flatMap(asSize)
        else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func copyElement(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return nil }
        return (v as! AXUIElement)
    }

    static func copyElements(_ el: AXUIElement, _ attr: String) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    static func copyBool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == CFBooleanGetTypeID()
        else { return nil }
        return CFBooleanGetValue((v as! CFBoolean))
    }

    static func copyString(_ el: AXUIElement, _ attr: String) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func isAXError(_ v: AnyObject) -> Bool {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return false }
        return AXValueGetType(v as! AXValue) == .axError
    }

    private static func asString(_ v: AnyObject) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func asPoint(_ v: AnyObject) -> CGPoint? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    private static func asSize(_ v: AnyObject) -> CGSize? {
        guard CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    private static func valueString(_ v: AnyObject?) -> String? {
        guard let v else { return nil }
        if let s = v as? String { return s }
        if CFGetTypeID(v) == CFBooleanGetTypeID() { return nil }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func truncate(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n)) + "…"
    }
}
