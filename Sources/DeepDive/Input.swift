import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Synthesizes mouse and keyboard events. Every event is tagged so the stop hotkey can ignore our own input.
final class InputController {
    static let marker: Int64 = 0x4450_4456  // "DPDV"
    private let source = CGEventSource(stateID: .hidSystemState)
    /// Receives the events instead of the system (tests only).
    private let sink: ((CGEvent) -> Void)?

    init(sink: ((CGEvent) -> Void)? = nil) {
        self.sink = sink
    }

    /// Mouse events start from the live modifier state; clear it so a held key (the talk key, say) never turns
    /// DeepDive's click into an Option-click or Command-click.
    private func post(_ event: CGEvent?, clearFlags: Bool = false) {
        guard let event else { return }
        if clearFlags { event.flags = [] }
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        if let sink { return sink(event) }
        event.post(tap: .cghidEventTap)
    }

    func moveMouse(to p: CGPoint) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left), clearFlags: true)
    }

    /// Every button press is followed by its release, with nothing in between that can stop it, so a stop
    /// never leaves the mouse button held down.
    func click(at p: CGPoint, double: Bool = false) {
        moveMouse(to: p)
        usleep(30_000)
        for clickState in 1...(double ? 2 : 1) {
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
            post(down, clearFlags: true)
            usleep(20_000)
            post(up, clearFlags: true)
            usleep(40_000)
        }
    }

    /// The points of a drag along `path`, at most `spacing` apart. `corner` marks the points of `path` itself.
    static func steps(along path: [CGPoint], spacing: CGFloat) -> [(point: CGPoint, corner: Bool)] {
        zip(path, path.dropFirst()).flatMap { a, b in
            let n = max(1, Int((hypot(b.x - a.x, b.y - a.y) / spacing).rounded(.up)))
            return (1...n).map { i in
                let t = CGFloat(i) / CGFloat(n)
                return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), i == n)
            }
        }
    }

    /// Whether a path turns by more than about 30 degrees at `b`.
    static func turnsSharply(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
        let (u, v) = (CGVector(dx: b.x - a.x, dy: b.y - a.y), CGVector(dx: c.x - b.x, dy: c.y - b.y))
        let lengths = hypot(u.dx, u.dy) * hypot(v.dx, v.dy)
        return lengths > 0 && (u.dx * v.dx + u.dy * v.dy) / lengths < 0.866
    }

    /// Presses the mouse button at the first point, moves along the path and releases it at the last one.
    /// The button is always released. If the task is stopped, or another app comes to the front, a drag that
    /// `drops` something goes back to where it began first, so nothing lands half-way; a drawn line just ends.
    func drag(along path: [CGPoint], drops: Bool, stillInFront: () -> Bool = { true }) throws {
        guard let start = path.first, path.count > 1 else { return }
        var last = start
        func send(_ type: CGEventType, _ p: CGPoint) {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
            e?.setIntegerValueField(.mouseEventClickState, value: 1)
            e?.setIntegerValueField(.mouseEventDeltaX, value: Int64((p.x - last.x).rounded()))
            e?.setIntegerValueField(.mouseEventDeltaY, value: Int64((p.y - last.y).rounded()))
            post(e, clearFlags: true)
            last = p
        }
        func giveUp(_ error: Error) throws -> Never {
            if drops {
                // Another app's window may lie over the start by now: Escape ends the drag without a drop.
                if !stillInFront() { press(code: KeyMap.named["esc"]!) }
                send(.leftMouseDragged, start)
                usleep(20_000)
            }
            send(.leftMouseUp, last)
            throw error
        }
        moveMouse(to: start)
        usleep(30_000)
        send(.leftMouseDown, start)
        // Lists and icons start a drag only after the button was held for a moment.
        usleep(drops ? 100_000 : 20_000)
        var corner = 0
        for (i, step) in Self.steps(along: path, spacing: drops ? 8 : 10).enumerated() {
            if Task.isCancelled { try giveUp(CancellationError()) }
            if i % 8 == 7, !stillInFront() { try giveUp(ToolError("Another app came to the front while dragging; stopped.")) }
            send(.leftMouseDragged, step.point)
            // The first move makes the app pick the item up, which takes a moment: a drop before that is lost.
            // Web canvases may look at the mouse only once per frame (17 ms), and frames can be late: stay on a
            // sharp corner and at the end for more than two, or the corner is cut off. A curve can lose a point.
            var pause: UInt32 = 5_000
            if step.corner {
                corner += 1
                let sharp = corner == path.count - 1 || Self.turnsSharply(path[corner - 1], path[corner], path[corner + 1])
                pause = sharp ? 45_000 : 17_000
            }
            usleep(drops && i == 0 ? 200_000 : pause)
        }
        if drops {
            // Give the target time to notice the item above it; some look only when the mouse moves.
            for dx in [1.0, 0.0] {
                usleep(80_000)
                send(.leftMouseDragged, CGPoint(x: path[path.count - 1].x + dx, y: path[path.count - 1].y))
            }
            usleep(80_000)
        }
        if Task.isCancelled { try giveUp(CancellationError()) }
        guard stillInFront() else { try giveUp(ToolError("Another app came to the front while dragging; stopped.")) }
        send(.leftMouseUp, last)
        usleep(20_000)
    }

    func scroll(at p: CGPoint, dx: Int32, dy: Int32, steps: Int) throws {
        moveMouse(to: p)
        usleep(30_000)
        for _ in 0..<max(1, steps) {
            if Task.isCancelled { throw CancellationError() }
            post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0), clearFlags: true)
            usleep(15_000)
        }
    }

    /// Types text as Unicode (bypasses the input method, so Chinese works directly).
    /// Newlines are typed as Shift+Return so they don't submit forms or send chat messages.
    /// Stops between chunks if the task is cancelled.
    /// `stillInFront` is checked before every chunk, so text never lands in an app that came to the front mid-way.
    func type(_ text: String, stillInFront: () -> Bool = { true }) throws {
        let parts = text.components(separatedBy: "\n")
        for (i, part) in parts.enumerated() {
            if i > 0 {
                if Task.isCancelled { throw CancellationError() }
                guard stillInFront() else { throw ToolError("Another app came to the front while typing; stopped typing.") }
                press(code: KeyMap.returnKey, flags: .maskShift)
            }
            let units = Array(part.utf16)
            var start = 0
            while start < units.count {
                if Task.isCancelled { throw CancellationError() }
                guard stillInFront() else { throw ToolError("Another app came to the front while typing; stopped typing.") }
                var end = min(start + 16, units.count)
                if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
                let chunk = Array(units[start..<end])
                for keyDown in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown)
                    e?.flags = []
                    e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(e)
                }
                usleep(10_000)
                start = end
            }
        }
    }

    /// Key down, then key up, always both. Modifiers are flags on these two events, never separate
    /// key presses, so a stop can't leave a key or modifier held down.
    func press(code: CGKeyCode, flags: CGEventFlags = []) {
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        post(down)
        usleep(15_000)
        post(up)
        usleep(30_000)
    }

    /// Presses a combo like "cmd+shift+t", "return", "esc".
    /// Character keys are looked up on the active keyboard layout (read again on every call, so a layout switch
    /// mid-task is picked up), so "cmd+z" presses the key that types "z" on AZERTY, QWERTZ, Dvorak and so on.
    func press(combo: String) throws {
        let tokens = combo.lowercased().replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var flags: CGEventFlags = []
        var characters: [String] = []
        var named: CGKeyCode?
        var plusKey = false
        for (i, t) in tokens.enumerated() {
            // "cmd++": the last empty token means the "+" key itself.
            if t.isEmpty, i == tokens.count - 1 { plusKey = true; continue }
            switch t {
            case "cmd", "command", "⌘", "meta", "super": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default:
                if let code = KeyMap.named[t] { named = code } else if t.count == 1 { characters.append(t) } else {
                    throw ToolError("Unknown key '\(t)' in '\(combo)'")
                }
            }
        }
        var key = named
        if !characters.isEmpty || plusKey {
            let layout = KeyboardLayout.current()
            let command = flags.contains(.maskCommand)
            for c in characters {
                guard let code = layout.code(for: c, command: command) else {
                    throw ToolError("The key '\(c)' in '\(combo)' is not on the current keyboard layout")
                }
                key = code
            }
            if plusKey {
                if let code = layout.code(for: "+", command: command) {
                    key = code
                } else if let code = layout.code(for: "=", command: command) {
                    key = code
                    flags.insert(.maskShift)
                } else {
                    throw ToolError("The key '+' in '\(combo)' is not on the current keyboard layout")
                }
            }
        }
        guard let key else { throw ToolError("No non-modifier key in '\(combo)'") }
        press(code: key, flags: flags)
    }
}

struct ToolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum KeyMap {
    static let returnKey: CGKeyCode = 36

    /// Keys that are not characters: the same virtual key code on every layout.
    static let named: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
        "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
        "arrowleft": 123, "arrowright": 124, "arrowdown": 125, "arrowup": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    ]

    /// Character keys of the US (ANSI) layout: used only when the active layout can't be read.
    static let ansiCharacters: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
        "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    /// The digit row's key codes. They are the same physical keys on every layout, even where the digits
    /// themselves need Shift (AZERTY), so a missing digit falls back to them.
    static let digitRow: [String: CGKeyCode] = [
        "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
    ]

    /// Key codes of the main typing block that produce characters: the ANSI/ISO block without Return, Tab and Space,
    /// plus the two JIS keys. The keypad is left out, so "1" never ends up on the keypad's 1.
    static let characterKeyCodes: [CGKeyCode] = (0...50).map { CGKeyCode($0) }.filter { ![36, 48, 49].contains($0) } + [93, 94]

    /// Keeps the keys of one layout layer (key code → the character it types) that shortcuts can use:
    /// main-block keys typing one visible character, lowercased. Control characters and whitespace are dropped.
    static func characterKeys(from table: [CGKeyCode: String]) -> [CGKeyCode: String] {
        var keys: [CGKeyCode: String] = [:]
        for code in characterKeyCodes {
            guard let raw = table[code], raw.count == 1 else { continue }
            let c = raw.lowercased()
            guard c.count == 1, let scalar = c.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar), !CharacterSet.whitespacesAndNewlines.contains(scalar)
            else { continue }
            keys[code] = c
        }
        return keys
    }

    /// Builds character → key code from one layout layer; when several keys type the same character,
    /// the lowest key code wins.
    static func characterMap(from table: [CGKeyCode: String]) -> [String: CGKeyCode] {
        var map: [String: CGKeyCode] = [:]
        for (code, c) in characterKeys(from: table).sorted(by: { $0.key < $1.key }) where map[c] == nil {
            map[c] = code
        }
        return map
    }

    /// Whether a character is one shortcuts are named by: an ASCII letter or digit.
    static func isShortcutCharacter(_ c: String) -> Bool {
        c.count == 1 && c.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }
}

/// The active keyboard layout as two character → key code maps: the plain layer, and the layer seen while
/// Command is held (they differ on layouts such as "Dvorak – QWERTY ⌘" and on non-Latin layouts, whose
/// Command layer is QWERTY).
struct KeyboardLayout {
    /// Key code → character, per layer.
    let plainKeys: [CGKeyCode: String]
    let commandKeys: [CGKeyCode: String]
    /// Character → key code, per layer.
    let plain: [String: CGKeyCode]
    let command: [String: CGKeyCode]

    static let ansi: KeyboardLayout = {
        let table = Dictionary(KeyMap.ansiCharacters.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        return KeyboardLayout(plainTable: table, commandTable: table)
    }()

    /// From the raw layer tables (key code → character), as `UCKeyTranslate` gives them.
    init(plainTable: [CGKeyCode: String], commandTable: [CGKeyCode: String]) {
        plainKeys = KeyMap.characterKeys(from: plainTable)
        commandKeys = KeyMap.characterKeys(from: commandTable)
        plain = KeyMap.characterMap(from: plainTable)
        command = KeyMap.characterMap(from: commandTable)
    }

    /// The key code that types `c`, using the Command layer for Command shortcuts and the plain layer otherwise.
    /// A character missing from that layer may come from the other layer, or for digits from the digit row,
    /// but never from a key that types a letter or digit in the layer in use: pressing such a key would
    /// trigger another shortcut than the one asked for (and checked for risk).
    func code(for c: String, command useCommand: Bool) -> CGKeyCode? {
        let (primary, primaryKeys, secondary) = useCommand ? (command, commandKeys, plain) : (plain, plainKeys, command)
        if let code = primary[c] { return code }
        for candidate in [secondary[c], KeyMap.digitRow[c]] {
            guard let code = candidate else { continue }
            if let other = primaryKeys[code], KeyMap.isShortcutCharacter(other) { continue }
            return code
        }
        return nil
    }

    /// The layout in use now. Falls back to the ASCII-capable layout when the current input source has no
    /// layout data (some input methods), and to the US layout only when neither can be read.
    static func current() -> KeyboardLayout {
        // Text Input Sources must be read on the main thread.
        let read = { () -> KeyboardLayout? in
            for copy in [TISCopyCurrentKeyboardLayoutInputSource, TISCopyCurrentASCIICapableKeyboardLayoutInputSource] {
                guard let source = copy()?.takeRetainedValue(),
                      let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
                let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
                let plain = translate(data, modifiers: 0)
                let command = translate(data, modifiers: UInt32((cmdKey >> 8) & 0xFF))
                if !plain.isEmpty { return KeyboardLayout(plainTable: plain, commandTable: command) }
            }
            return nil
        }
        let layout = Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
        return layout ?? .ansi
    }

    /// What each key code 0..<128 types on a `uchr` layout with the given modifier state, ignoring dead keys.
    private static func translate(_ data: Data, modifiers: UInt32) -> [CGKeyCode: String] {
        var table: [CGKeyCode: String] = [:]
        let keyboardType = UInt32(LMGetKbdType())
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in 0..<128 {
                var deadKeyState: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), modifiers, keyboardType,
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                                            chars.count, &length, &chars)
                if status == noErr, length > 0 { table[CGKeyCode(code)] = String(utf16CodeUnits: chars, count: length) }
            }
        }
        return table
    }
}
