import CoreGraphics
import Foundation
import Testing

@testable import deepdive

@Suite("Snapshot: menu bar line")
struct MenuBarLineTests {
    @Test func skipsTheAppleMenuAndUntitledItems() {
        let titles = ["Apple", "Notes", "File", "", "Edit", "  ", "Window", "Help"]
        #expect(SnapshotFormat.menuIndices(titles: titles) == [1, 2, 4, 6, 7])
    }

    @Test func capsTheNumberOfMenus() {
        let titles = ["Apple"] + (1...40).map { "Menu \($0)" }
        let picked = SnapshotFormat.menuIndices(titles: titles)
        #expect(picked.count == SnapshotFormat.maxMenus)
        #expect(picked.first == 1)
    }

    @Test func emptyMenuBarHasNoLine() {
        #expect(SnapshotFormat.menuIndices(titles: ["Apple"]).isEmpty)
        #expect(SnapshotFormat.menuBarLine([]) == nil)
    }

    @Test func compactLineWithIdsAndOpenMarker() {
        let line = SnapshotFormat.menuBarLine([
            .init(id: 1, title: "File"),
            .init(id: 2, title: "Edit", open: true),
            .init(id: 3, title: "Some \"very\" long menu title that goes on and on"),
        ])
        #expect(line == "Menu bar: [1] File · [2] Edit (open) · [3] Some 'very' long menu ti…")
    }

    @Test func lineStaysSmall() {
        let menus = (1...SnapshotFormat.maxMenus).map { SnapshotFormat.MenuEntry(id: $0, title: String(repeating: "M", count: 100)) }
        let line = SnapshotFormat.menuBarLine(menus) ?? ""
        #expect(line.count < 600)
    }
}

@Suite("Snapshot: other windows")
struct WindowListTests {
    @Test func listsTitlesWithIdsAndKinds() {
        let line = SnapshotFormat.windowsLine([
            .init(id: 40, title: "Untitled 2"),
            .init(id: 41, title: "Fonts", kind: "floating"),
            .init(id: 42, title: ""),
        ])
        #expect(line == "Other windows of this app (focus_window to switch): [40] \"Untitled 2\", [41] \"Fonts\" (floating), [42] \"untitled\"")
    }

    @Test func blockedWindowsHaveNoTitleOrId() {
        let line = SnapshotFormat.windowsLine([.init(id: nil, title: "Stripe Dashboard", hidden: true)]) ?? ""
        #expect(!line.contains("Stripe"))
        #expect(!line.contains("["))
        #expect(line.contains("blocked site"))
    }

    @Test func capsTheList() {
        let windows = (1...12).map { (i: Int) in SnapshotFormat.WindowEntry(id: i, title: "W" + String(i)) }
        let line = SnapshotFormat.windowsLine(windows) ?? ""
        #expect(line.contains("[8] \"W8\""))
        #expect(!line.contains("W9"))
        #expect(line.hasSuffix("+4 more"))
    }

    @Test func noOtherWindowsNoLine() {
        #expect(SnapshotFormat.windowsLine([]) == nil)
    }

    @Test func windowKinds() {
        #expect(SnapshotFormat.windowKind(subrole: "AXStandardWindow", minimized: false) == nil)
        #expect(SnapshotFormat.windowKind(subrole: "AXFloatingWindow", minimized: false) == "floating")
        #expect(SnapshotFormat.windowKind(subrole: "AXSystemDialog", minimized: false) == "dialog")
        #expect(SnapshotFormat.windowKind(subrole: "AXStandardWindow", minimized: true) == "minimized")
        #expect(SnapshotFormat.isPanel(subrole: "AXFloatingWindow"))
        #expect(SnapshotFormat.isPanel(subrole: "AXSystemDialog"))
        #expect(!SnapshotFormat.isPanel(subrole: "AXStandardWindow"))
        #expect(!SnapshotFormat.isPanel(subrole: nil))
    }
}

@Suite("Snapshot: budgets and clipping")
struct SnapshotBudgetTests {
    let budget = SnapshotBudget(maxLines: 10, maxNodes: 100, seconds: 1, maxPanelLines: 3)

    @Test func goesOnWithinBudget() {
        #expect(budget.stop(lines: 9, nodes: 99, elapsed: 0.9) == nil)
    }

    @Test func stopsAtEachLimit() {
        #expect(budget.stop(lines: 10, nodes: 0, elapsed: 0) == .lines)
        #expect(budget.stop(lines: 0, nodes: 100, elapsed: 0) == .nodes)
        #expect(budget.stop(lines: 0, nodes: 0, elapsed: 1) == .time)
        // Time wins: a huge page is the reason, not the element count.
        #expect(budget.stop(lines: 10, nodes: 100, elapsed: 2) == .time)
    }

    @Test func panelLimitIsLowerButNeverAboveTheTotal() {
        #expect(budget.stop(lines: 5, lineLimit: 5, nodes: 0, elapsed: 0) == .lines)
        #expect(budget.stop(lines: 4, lineLimit: 5, nodes: 0, elapsed: 0) == nil)
        #expect(budget.stop(lines: 10, lineLimit: 50, nodes: 0, elapsed: 0) == .lines)
    }

    @Test func notesExplainWhy() {
        #expect(budget.note(nil) == nil)
        #expect(budget.note(.lines)?.contains("more elements omitted") == true)
        #expect(budget.note(.time)?.contains("very large") == true)
        #expect(budget.note(.nodes) == budget.note(.time))
    }

    @Test func defaultsKeepSnapshotsFast() {
        let d = SnapshotBudget()
        #expect(d.maxLines == 350)
        #expect(d.seconds <= 3)
        #expect(d.maxPanelLines < d.maxLines)
    }

    @Test func webAreaNarrowsTheClip() {
        let window = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let page = CGRect(x: 0, y: 100, width: 1000, height: 700)
        #expect(SnapshotFormat.clip(window, entering: page) == page)
        // Content scrolled above the page viewport, under the toolbar, is now outside the clip.
        let scrolledAway = CGRect(x: 10, y: 20, width: 100, height: 30)
        #expect(SnapshotFormat.clip(window, entering: page)?.intersects(scrolledAway) == false)
    }

    @Test func clipIgnoresMissingOrEmptyFrames() {
        let window = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(SnapshotFormat.clip(window, entering: nil) == window)
        #expect(SnapshotFormat.clip(window, entering: .zero) == window)
        #expect(SnapshotFormat.clip(nil, entering: window) == window)
        // A web area outside the window does not hide everything.
        #expect(SnapshotFormat.clip(window, entering: CGRect(x: 500, y: 500, width: 10, height: 10)) == window)
    }
}

@Suite("Chromium and Electron detection")
struct WebAppsTests {
    @Test(arguments: [
        "com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac", "com.microsoft.edgemac.Beta",
        "com.brave.Browser", "company.thebrowser.Browser", "org.chromium.Chromium", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ])
    func knownChromiumBrowsers(_ id: String) {
        #expect(WebApps.isChromiumBrowser(bundleID: id))
    }

    @Test(arguments: ["com.apple.Safari", "org.mozilla.firefox", "com.google.Chromecast", "com.brave.BrowserHelper", ""])
    func notChromium(_ id: String) {
        #expect(!WebApps.isChromiumBrowser(bundleID: id))
    }

    @Test func nilBundleID() {
        #expect(!WebApps.isChromiumBrowser(bundleID: nil))
    }

    @Test func electronIsDetectedByItsFramework() {
        let slack = URL(fileURLWithPath: "/Applications/Slack.app")
        let notes = URL(fileURLWithPath: "/System/Applications/Notes.app")
        let present: Set<String> = ["/Applications/Slack.app/Contents/Frameworks/Electron Framework.framework"]
        #expect(WebApps.isElectronApp(bundleURL: slack, fileExists: { present.contains($0) }))
        #expect(!WebApps.isElectronApp(bundleURL: notes, fileExists: { present.contains($0) }))
        #expect(!WebApps.isElectronApp(bundleURL: nil, fileExists: { _ in true }))
        // Only app bundles count.
        #expect(!WebApps.isElectronApp(bundleURL: URL(fileURLWithPath: "/Users/x/tool"), fileExists: { _ in true }))
    }

    @Test func enhancedUIOnlyForChromiumAndElectron() {
        let app = URL(fileURLWithPath: "/Applications/Some.app")
        #expect(WebApps.wantsEnhancedUI(bundleID: "com.google.Chrome", bundleURL: app, fileExists: { _ in false }))
        #expect(WebApps.wantsEnhancedUI(bundleID: "com.example.chat", bundleURL: app, fileExists: { _ in true }))
        #expect(!WebApps.wantsEnhancedUI(bundleID: "com.apple.TextEdit", bundleURL: app, fileExists: { _ in false }))
        #expect(!WebApps.wantsEnhancedUI(bundleID: "com.apple.Safari", bundleURL: app, fileExists: { _ in false }))
    }

    @Test func retriesOnlyOnceAndOnlyWhenSparse() {
        #expect(WebApps.shouldRetry(justEnabled: true, elementCount: 3))
        #expect(!WebApps.shouldRetry(justEnabled: true, elementCount: 40))
        #expect(!WebApps.shouldRetry(justEnabled: false, elementCount: 0))
    }

    @Test func settlePresetForEnablingIsShort() {
        let t = UISettle.Timing.afterEnablingAccessibility
        #expect(t.minimum >= 0 && t.quiet > 0 && t.maximum > t.minimum + t.quiet)
        #expect(t.maximum <= 2)
    }
}

@Suite("Tools: windows")
struct WindowToolTests {
    @Test func focusWindowIsOffered() {
        let names = Tools.definitions(vision: false).compactMap { $0["function"]?["name"]?.string }
        #expect(names.contains("focus_window"))
    }

    @Test func promptDescribesMenuBarAndWindows() {
        let prompt = Tools.systemPrompt(vision: false)
        #expect(prompt.contains("Menu bar:"))
        #expect(prompt.contains("focus_window"))
    }
}

@Suite("Menu item marks")
struct MenuItemMarkTests {
    private func line(_ mark: String?, role: String = "AXMenuItem", enabled: Bool = true) -> String? {
        var a = ScreenReader.Attrs()
        a.role = role
        a.title = "Bold"
        a.frame = CGRect(x: 0, y: 0, width: 100, height: 20)
        a.enabled = enabled
        a.mark = mark
        return ScreenReader.describe(a, label: "Bold", parentText: nil)
    }

    @Test func aMarkedItemIsChecked() {
        #expect(line("✓") == "MenuItem \"Bold\" (checked)")
        #expect(line("•") == "MenuItem \"Bold\" (checked)")
        #expect(line("✓", enabled: false) == "MenuItem \"Bold\" (checked) (disabled)")
        #expect(line("-") == "MenuItem \"Bold\" (partly checked)")
    }

    @Test func otherItemsAreUnchanged() {
        #expect(line(nil) == "MenuItem \"Bold\"")
        #expect(line("") == "MenuItem \"Bold\"")
        #expect(line("◆") == "MenuItem \"Bold\"")
        #expect(line("✓", role: "AXButton") == "Button \"Bold\"")
    }
}
