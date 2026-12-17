import AppKit

/// Global stop hotkey (Control+Option+Esc) that cancels the running task from any app.
final class Stopper {
    static let shared = Stopper()

    private let lock = NSLock()
    private var current: Task<Void, Never>?
    fileprivate var tap: CFMachPort?
    var onStop: (() -> Void)?

    func track(_ task: Task<Void, Never>?) {
        lock.lock()
        current = task
        lock.unlock()
    }

    func stop() {
        lock.lock()
        let task = current
        lock.unlock()
        guard let task, !task.isCancelled else { return }
        task.cancel()
        onStop?()
    }

    /// Needs Accessibility (or Input Monitoring) permission; returns false if the tap can't be created.
    func installHotkey() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = Stopper.shared.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                } else if type == .keyDown,
                          event.getIntegerValueField(.eventSourceUserData) != InputController.marker,
                          event.getIntegerValueField(.keyboardEventKeycode) == 53,
                          event.flags.contains(.maskControl), event.flags.contains(.maskAlternate)
                {
                    Stopper.shared.stop()
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil)
        else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }
}
