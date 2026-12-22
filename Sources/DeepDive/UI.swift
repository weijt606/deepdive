import Foundation

/// Terminal output and prompts.
enum UI {
    private static let lock = NSLock()
    private static let color = isatty(STDOUT_FILENO) != 0

    private static func out(_ code: String, _ text: String) {
        lock.lock()
        defer { lock.unlock() }
        print(color ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text)
        fflush(stdout)
    }

    static func info(_ s: String) { out("0", s) }
    static func dim(_ s: String) { out("2", s) }
    static func action(_ s: String) { out("36", "→ " + s) }
    static func warn(_ s: String) { out("33", s) }
    static func error(_ s: String) { out("31", "✗ " + s) }
    static func success(_ s: String) { out("32", "✓ " + s) }

    static func ask(_ prompt: String) -> String? {
        lock.lock()
        print(color ? "\u{1B}[35m\(prompt)\u{1B}[0m " : prompt + " ", terminator: "")
        fflush(stdout)
        lock.unlock()
        return readLine()
    }

    static func confirm(_ what: String) -> Bool {
        let answer = ask(L("⚠️  About to do this: \(what)\n   Go ahead? [y/N]", "⚠️  即将执行：\(what)\n   确认执行吗？[y/N]"))?.trimmingCharacters(in: .whitespaces).lowercased()
        return answer == "y" || answer == "yes" || answer == "是"
    }
}
