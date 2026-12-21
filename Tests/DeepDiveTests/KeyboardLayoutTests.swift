import CoreGraphics
import Testing

@testable import deepdive

/// Layer tables shaped like what `UCKeyTranslate` returns: key code → character.
private func table(_ pairs: [(CGKeyCode, String)]) -> [CGKeyCode: String] {
    Dictionary(pairs, uniquingKeysWith: { a, _ in a })
}

/// The US layout as a raw table, with the non-character keys a real layout also reports.
private let usTable: [CGKeyCode: String] = {
    var t = Dictionary(KeyMap.ansiCharacters.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
    t[36] = "\r"; t[48] = "\t"; t[49] = " "; t[51] = "\u{8}"; t[53] = "\u{1b}"; t[123] = "\u{1c}"
    t[83] = "1"; t[65] = "."  // keypad
    return t
}()

/// French AZERTY (plain layer): A/Q and Z/W swapped, M next to L, digits need Shift.
private let azertyTable: [CGKeyCode: String] = {
    var t = usTable
    t[0] = "q"; t[12] = "a"; t[6] = "w"; t[13] = "z"; t[41] = "m"; t[46] = ","; t[43] = ";"
    for (code, c) in [(18, "&"), (19, "é"), (20, "\""), (21, "'"), (23, "("), (22, "§"), (26, "è"), (28, "!"), (25, "ç"), (29, "à")] {
        t[CGKeyCode(code)] = c
    }
    return t
}()

/// Russian (plain layer): Cyrillic letters only.
private let russianTable: [CGKeyCode: String] = {
    var t = usTable
    let cyrillic = "фывапролдячсмитьбюйцукенгшщзхъжэё"
    for (i, (_, code)) in KeyMap.ansiCharacters.filter({ $0.key.first!.isLetter }).sorted(by: { $0.value < $1.value }).enumerated() {
        t[code] = String(cyrillic[cyrillic.index(cyrillic.startIndex, offsetBy: i)])
    }
    return t
}()

/// Dvorak: Q where US has X, etc. Only the keys the tests use.
private let dvorakTable: [CGKeyCode: String] = {
    var t = usTable
    t[7] = "q"; t[12] = "'"; t[6] = ";"; t[44] = "z"; t[13] = ","; t[43] = "w"; t[8] = "j"; t[38] = "h"; t[4] = "d"; t[2] = "e"
    t[14] = "."; t[34] = "c"; t[31] = "r"; t[1] = "o"
    return t
}()

@Suite("Keyboard layouts")
struct KeyboardLayoutTests {
    @Test func usTableMatchesAnsiMap() {
        #expect(KeyMap.characterMap(from: usTable) == KeyMap.ansiCharacters)
    }

    @Test func ignoresNonCharacterAndKeypadKeys() {
        let map = KeyMap.characterMap(from: usTable)
        #expect(map["\r"] == nil && map["\t"] == nil && map[" "] == nil && map["\u{1b}"] == nil)
        #expect(map["1"] == 18)  // not keypad 83
        #expect(map["."] == 47)  // not keypad 65
    }

    @Test func lowestKeyCodeWinsForDuplicates() {
        let map = KeyMap.characterMap(from: table([(50, "<"), (10, "<"), (12, "Q")]))
        #expect(map["<"] == 10)
        #expect(map["q"] == 12)  // stored lowercase
    }

    @Test func azertyShortcutsHitTheRightKeys() {
        let layout = KeyboardLayout(plainTable: azertyTable, commandTable: azertyTable)
        #expect(layout.code(for: "z", command: true) == 13)
        #expect(layout.code(for: "w", command: true) == 6)
        #expect(layout.code(for: "q", command: true) == 0)
        #expect(layout.code(for: "a", command: true) == 12)
        #expect(layout.code(for: "m", command: true) == 41)
        // Digits need Shift on AZERTY: the digit row, whose plain characters are not letters or digits.
        #expect(layout.code(for: "1", command: true) == 18)
        #expect(layout.code(for: "0", command: false) == 29)
    }

    @Test func dvorakUsesItsOwnPositions() {
        let layout = KeyboardLayout(plainTable: dvorakTable, commandTable: dvorakTable)
        #expect(layout.code(for: "q", command: true) == 7)
        #expect(layout.code(for: "w", command: true) == 43)
        #expect(layout.code(for: "z", command: true) == 44)
    }

    @Test func dvorakQwertyCommandUsesTheCommandLayer() {
        // "Dvorak – QWERTY ⌘": Dvorak while typing, QWERTY while Command is held.
        let layout = KeyboardLayout(plainTable: dvorakTable, commandTable: usTable)
        #expect(layout.code(for: "q", command: true) == 12)
        #expect(layout.code(for: "q", command: false) == 7)
    }

    @Test func nonLatinLayoutTakesLettersFromTheCommandLayer() {
        let layout = KeyboardLayout(plainTable: russianTable, commandTable: usTable)
        #expect(layout.code(for: "c", command: true) == 8)
        #expect(layout.code(for: "c", command: false) == 8)  // the plain layer types a Cyrillic letter there
    }

    @Test func neverFallsBackOntoAKeyThatTypesAnotherLetter() {
        // The plain layer lacks "q", and the other layer's "q" key types "a" here: refuse rather than press cmd+a.
        let plain = table([(0, "a"), (12, "a"), (13, "z")])
        let command = table([(12, "q")])
        let layout = KeyboardLayout(plainTable: plain, commandTable: command)
        #expect(layout.code(for: "q", command: false) == nil)
        #expect(layout.code(for: "x", command: false) == nil)
    }

    @Test func ansiFallbackIsTheOldMap() {
        #expect(KeyboardLayout.ansi.code(for: "z", command: true) == 6)
        #expect(KeyboardLayout.ansi.code(for: "q", command: false) == 12)
    }

    /// Whatever layout this machine uses, every letter and digit must be reachable.
    @MainActor @Test func liveLayoutHasLettersAndDigits() {
        let layout = KeyboardLayout.current()
        for c in "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init) {
            #expect(layout.code(for: c, command: true) != nil, "missing \(c) with Command")
            #expect(layout.code(for: c, command: false) != nil, "missing \(c)")
        }
    }

    @Test func liveLayoutReadsOffTheMainThread() async {
        let layout = await Task.detached { KeyboardLayout.current() }.value
        #expect(layout.code(for: "a", command: true) != nil)
    }
}
