import AppKit
import ApplicationServices

/// Synthesizes mouse and keyboard events. Every event is tagged so the stop hotkey can ignore our own input.
final class InputController {
    static let marker: Int64 = 0x4450_4456  // "DPDV"
    private let source = CGEventSource(stateID: .hidSystemState)

    /// Mouse events start from the live modifier state; clear it so a held key (the talk key, say) never turns
    /// DeepDive's click into an Option-click or Command-click.
    private func post(_ event: CGEvent?, clearFlags: Bool = false) {
        guard let event else { return }
        if clearFlags { event.flags = [] }
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event.post(tap: .cghidEventTap)
    }

    func moveMouse(to p: CGPoint) {
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left), clearFlags: true)
    }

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
    func press(combo: String) throws {
        let tokens = combo.lowercased().replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for (i, t) in tokens.enumerated() {
            // "cmd++" → the last empty token means the "+" key itself... we map it to "=" with shift.
            if t.isEmpty, i == tokens.count - 1 { key = KeyMap.codes["="]; flags.insert(.maskShift); continue }
            switch t {
            case "cmd", "command", "⌘", "meta", "super": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "alt", "option", "opt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default:
                guard let code = KeyMap.codes[t] else { throw ToolError("Unknown key '\(t)' in '\(combo)'") }
                key = code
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

    /// ANSI (US layout) virtual key codes.
    static let codes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
            "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26,
            "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
            "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
            "n": 45, "m": 46, ".": 47, "`": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
            "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
            "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
            "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        ]
        m["arrowleft"] = 123; m["arrowright"] = 124; m["arrowdown"] = 125; m["arrowup"] = 126
        return m
    }()
}
