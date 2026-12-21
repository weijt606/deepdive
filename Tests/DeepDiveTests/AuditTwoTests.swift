import Testing
@testable import deepdive

@Suite("Second audit: menu items, other windows, private menus")
struct AuditTwoTests {
    @Test func menuShortcutsAreRebuilt() {
        // ⌘⌫ (Move to Trash) arrives as a control character plus key code 51.
        #expect(Agent.menuShortcut(char: "\u{8}", virtualKey: 51, glyph: nil, modifiers: 0) == "cmd+delete")
        #expect(Agent.menuShortcut(char: nil, virtualKey: nil, glyph: 23, modifiers: 0) == "cmd+delete")
        #expect(Agent.menuShortcut(char: "O", virtualKey: nil, glyph: nil, modifiers: 0) == "cmd+o")
        #expect(Agent.menuShortcut(char: "\u{F701}", virtualKey: 125, glyph: nil, modifiers: 0) == "cmd+down")
        #expect(Agent.menuShortcut(char: "S", virtualKey: nil, glyph: nil, modifiers: 1) == "cmd+shift+s")
        #expect(Agent.menuShortcut(char: nil, virtualKey: 49, glyph: nil, modifiers: 2) == "cmd+alt+space")
        #expect(Agent.menuShortcut(char: "Q", virtualKey: nil, glyph: nil, modifiers: 8 | 4) == "ctrl+q")
        #expect(Agent.menuShortcut(char: nil, virtualKey: nil, glyph: nil, modifiers: 0) == nil)
    }

    @Test func menuShortcutsGetTheSameChecksAsKeys() {
        let trash = Agent.menuShortcut(char: "\u{8}", virtualKey: 51, glyph: nil, modifiers: 0)!
        #expect(Agent.isDestructiveCombo(trash))
        let launcher = Agent.menuShortcut(char: nil, virtualKey: 49, glyph: nil, modifiers: 0)!
        #expect(Agent.isLauncherCombo(launcher))
        #expect(Agent.isOpenCombo(Agent.menuShortcut(char: "o", virtualKey: nil, glyph: nil, modifiers: 0)!))
    }

    @Test(arguments: ["Open With", "打开方式", "Services", "服务", " services ", "Quick Actions", "快速操作"])
    func riskySubmenus(_ title: String) {
        #expect(Agent.isRiskySubmenu(title))
    }

    @Test(arguments: ["File", "Edit", "Open Recent", "Window"])
    func ordinarySubmenus(_ title: String) {
        #expect(!Agent.isRiskySubmenu(title))
    }

    @Test func trashLabelsAreRisky() {
        #expect(Policy.looksRisky("Move to Trash"))
        #expect(Policy.looksRisky("移到废纸篓"))
        #expect(Policy.looksRisky("Move to Bin"))
    }

    @Test func uncheckedWindowsShowNoTitleOrId() {
        let line = SnapshotFormat.windowsLine([.init(id: nil, title: "Billing – Stripe", unchecked: true)]) ?? ""
        #expect(!line.contains("Stripe"))
        #expect(line.contains("not checked"))
    }

    @Test func historyAndBookmarkMenusArePrivate() {
        for t in ["History", "Bookmarks", "历史记录", "书签"] { #expect(SnapshotFormat.isPrivateMenu(t)) }
        for t in ["File", "View", "Window", "Help"] { #expect(!SnapshotFormat.isPrivateMenu(t)) }
    }
}
