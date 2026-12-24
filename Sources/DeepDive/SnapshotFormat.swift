import CoreGraphics
import Foundation

/// The parts of a screen snapshot that need no accessibility access: menu bar and window lines,
/// budgets and clipping. Kept apart from `ScreenReader` so they can be unit tested.
enum SnapshotFormat {
    // MARK: - Menu bar

    /// The state shown by the character in front of a menu item: ✓ (or •) for on, a dash when it is on for only
    /// part of the selection. The Window menu's ◆ for a minimized window is not a state that a click switches.
    static func menuMark(_ mark: String?) -> String {
        switch mark?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" {
        case "", "◆": ""
        case "-", "–", "—", "−": " (partly checked)"
        default: " (checked)"
        }
    }

    /// At most this many top-level menus are listed.
    static let maxMenus = 16
    static let maxMenuTitle = 24

    /// Indices of the menu bar items to list: the Apple menu (always first) and untitled items are left out.
    static func menuIndices(titles: [String]) -> [Int] {
        var out: [Int] = []
        for (i, title) in titles.enumerated() where i > 0 {
            if ScreenReader.clean(title).isEmpty { continue }
            out.append(i)
            if out.count == maxMenus { break }
        }
        return out
    }

    struct MenuEntry: Equatable {
        let id: Int
        let title: String
        var open = false
    }

    /// One compact line, e.g. `Menu bar: [1] File · [2] Edit (open) · [3] View`. Nil when there is nothing to list.
    static func menuBarLine(_ menus: [MenuEntry]) -> String? {
        guard !menus.isEmpty else { return nil }
        let items = menus.map { m in
            "[\(m.id)] \(ScreenReader.truncate(ScreenReader.clean(m.title), maxMenuTitle))\(m.open ? " (open)" : "")"
        }
        return "Menu bar: " + items.joined(separator: " · ")
    }

    // MARK: - Windows

    /// At most this many other windows are listed.
    static let maxWindows = 8
    static let maxWindowTitle = 60

    struct WindowEntry: Equatable {
        /// Nil when the window may not be switched to (it shows a blocked site).
        let id: Int?
        let title: String
        var kind: String? = nil
        var hidden = false
        /// The page check did not finish in time: listed without title or id, like a blocked one.
        var unchecked = false
    }

    /// Menus whose items are page titles from the browsing history or bookmarks.
    static func isPrivateMenu(_ title: String) -> Bool {
        ["history", "bookmarks", "历史记录", "书签"].contains(title.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// Short note for a window's subrole and state, e.g. "floating", "dialog", "minimized".
    static func windowKind(subrole: String?, minimized: Bool) -> String? {
        var parts: [String] = []
        switch subrole {
        case "AXFloatingWindow", "AXSystemFloatingWindow": parts.append("floating")
        case "AXDialog", "AXSystemDialog": parts.append("dialog")
        default: break
        }
        if minimized { parts.append("minimized") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Windows that are read inline, next to the focused window: small floating panels and dialogs of the same app.
    static func isPanel(subrole: String?) -> Bool {
        ["AXFloatingWindow", "AXSystemFloatingWindow", "AXDialog", "AXSystemDialog"].contains(subrole ?? "")
    }

    /// One line listing the app's other windows, e.g. `Other windows: [40] "Notes 2", [41] "Fonts" (floating)`.
    static func windowsLine(_ windows: [WindowEntry]) -> String? {
        guard !windows.isEmpty else { return nil }
        let shown = windows.prefix(maxWindows).map { w -> String in
            if w.hidden { return "(a window showing a blocked site)" }
            if w.unchecked { return "(a window not checked in time)" }
            let title = ScreenReader.clean(w.title)
            var s = "\"\(title.isEmpty ? "untitled" : ScreenReader.truncate(title, maxWindowTitle))\""
            if let id = w.id { s = "[\(id)] " + s }
            if let kind = w.kind { s += " (\(kind))" }
            return s
        }
        var line = "Other windows of this app (focus_window to switch): " + shown.joined(separator: ", ")
        if windows.count > maxWindows { line += ", +\(windows.count - maxWindows) more" }
        return line
    }

    // MARK: - Clipping

    /// The visible area inside a web area: elements scrolled out of the page viewport are not listed,
    /// even where they would still overlap the window (under the toolbar, say).
    static func clip(_ current: CGRect?, entering frame: CGRect?) -> CGRect? {
        guard let frame, frame.width > 0, frame.height > 0 else { return current }
        guard let current else { return frame }
        let inter = current.intersection(frame)
        return inter.isNull ? current : inter
    }
}

/// Limits that keep one snapshot fast and small, however large the window or web page.
struct SnapshotBudget: Equatable {
    /// Listed elements.
    var maxLines = 350
    /// Accessibility nodes looked at.
    var maxNodes = 6000
    /// Wall-clock time for reading the whole window.
    var seconds: TimeInterval = 2.5
    /// Listed elements per floating panel or dialog read next to the focused window.
    var maxPanelLines = 60

    enum Stop: Equatable {
        case lines, nodes, time
    }

    /// Why reading has to stop now, or nil to go on. `lineLimit` is the current limit (lower inside a panel).
    func stop(lines: Int, lineLimit: Int? = nil, nodes: Int, elapsed: TimeInterval) -> Stop? {
        if elapsed >= seconds { return .time }
        if nodes >= maxNodes { return .nodes }
        if lines >= min(lineLimit ?? maxLines, maxLines) { return .lines }
        return nil
    }

    /// The note at the end of a truncated snapshot.
    func note(_ stop: Stop?) -> String? {
        switch stop {
        case nil: return nil
        case .lines: return "... (more elements omitted; scroll, or use screenshot)"
        case .nodes, .time:
            return "... (stopped reading: this window or page is very large; only the part listed above was read. Scroll, or use screenshot)"
        }
    }
}

/// Chromium browsers and Electron apps, which expose a full accessibility tree only when asked.
enum WebApps {
    static let chromiumBrowsers: [String] = [
        "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser",
        "org.chromium.Chromium", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    /// A known Chromium browser, including its beta, dev and canary channels ("com.google.Chrome.canary").
    static func isChromiumBrowser(bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return chromiumBrowsers.contains { id == $0.lowercased() || id.hasPrefix($0.lowercased() + ".") }
    }

    static let electronFramework = "Contents/Frameworks/Electron Framework.framework"

    static func isElectronApp(bundleURL: URL?, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        guard let bundleURL, bundleURL.pathExtension == "app" else { return false }
        return fileExists(bundleURL.appendingPathComponent(electronFramework).path)
    }

    /// Whether to set `AXEnhancedUserInterface`. It can break window animations and positioning in
    /// other apps, so it is set only for known Chromium browsers and Electron apps.
    static func wantsEnhancedUI(bundleID: String?, bundleURL: URL?,
                                fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool
    {
        isChromiumBrowser(bundleID: bundleID) || isElectronApp(bundleURL: bundleURL, fileExists: fileExists)
    }

    /// Fewer elements than this right after switching accessibility on means the tree is probably still being built.
    static let sparseElementCount = 10

    /// Read the window once more after a short wait: only the first time accessibility was switched on
    /// for a Chromium or Electron app, and only when the first reading came back nearly empty.
    static func shouldRetry(justEnabled: Bool, elementCount: Int) -> Bool {
        justEnabled && elementCount < sparseElementCount
    }
}
