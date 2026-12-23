import AppKit

/// Global keys, watched with a listen-only event tap (it never blocks or changes keystrokes):
/// Control+Option+Esc cancels the running task from any app, and an optional hold-to-talk key.
final class Stopper {
    static let shared = Stopper()

    private let lock = NSLock()
    private var cancelCurrent: (() -> Void)?
    fileprivate var tap: CFMachPort?
    fileprivate var talk: TalkKeyDetector?
    var onStop: (() -> Void)?
    /// Called on the main thread when the stop key is pressed while no task is running.
    var onIdleStop: (() -> Void)?
    /// Called on the main thread with hold-to-talk events.
    var onTalk: ((TalkKeyDetector.Event) -> Void)?

    func track<T>(_ task: Task<T, Never>?) {
        lock.lock()
        cancelCurrent = task.map { t in { t.cancel() } }
        stopRequestedAt = nil
        lock.unlock()
    }

    func untrack() {
        lock.lock()
        cancelCurrent = nil
        lock.unlock()
    }

    /// When the last stop was asked for (system uptime), until the agent reports that it stopped.
    private var stopRequestedAt: TimeInterval?

    /// Returns whether a task was running.
    @discardableResult
    func stop() -> Bool {
        lock.lock()
        let cancel = cancelCurrent
        cancelCurrent = nil
        if cancel != nil { stopRequestedAt = ProcessInfo.processInfo.systemUptime }
        lock.unlock()
        guard let cancel else { return false }
        cancel()
        onStop?()
        return true
    }

    /// Milliseconds since the stop was asked for, once; nil if the task was not stopped by the hotkey or Stop button.
    func takeStopLatency(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard let start = stopRequestedAt else { return nil }
        stopRequestedAt = nil
        return Int(((now - start) * 1000).rounded())
    }

    /// Needs Accessibility (or Input Monitoring) permission; returns false if the tap can't be created.
    func installHotkey(talkKey: VoiceSettings.TalkKey = .off) -> Bool {
        talk = TalkKeyDetector(talkKey)
        // Mouse buttons and scrolling are watched too: Option-click or Option-drag while the talk key is held is a gesture, not speech.
        let types: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                Stopper.shared.handle(type, event)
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

    /// Runs on the main thread (the tap's run loop source is on the main run loop).
    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // The talk key's release may have been lost while the tap was off: never keep recording on a guess.
            if let talkEvent = talk?.reset() { onTalk?(talkEvent) }
            return
        }
        // Ignore DeepDive's own synthetic input.
        guard event.getIntegerValueField(.eventSourceUserData) != InputController.marker else { return }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        var talkEvent: TalkKeyDetector.Event?
        if type == .keyDown {
            talkEvent = talk?.keyDown()
            if code == 53, event.flags.contains(.maskControl), event.flags.contains(.maskAlternate) {
                if !stop() { onIdleStop?() }
            }
        } else if type == .flagsChanged {
            talkEvent = talk?.flagsChanged(keyCode: code, flags: event.flags, time: ProcessInfo.processInfo.systemUptime)
        } else {
            talkEvent = talk?.otherInput()
        }
        if let talkEvent { onTalk?(talkEvent) }
    }
}
