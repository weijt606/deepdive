import AppKit
import ApplicationServices

/// Waits until the frontmost app's interface stops changing, instead of sleeping for a fixed time.
///
/// An `AXObserver` on the frontmost app records the time of every accessibility notification
/// (focus, values, layout, new or removed elements, windows, menus, page loads). The interface counts as
/// settled once no notification has arrived for a short quiet period. A cap keeps apps that never stop
/// changing (animations, video) from stalling a task. When no observer can be created, it falls back to
/// waiting the minimum time plus the quiet period.
final class UISettle {
    struct Timing: Equatable {
        /// Never report settled earlier than this, so a slow app has a moment to react at all.
        var minimum: TimeInterval
        /// How long the interface must stay unchanged.
        var quiet: TimeInterval
        /// Give up waiting after this long.
        var maximum: TimeInterval

        /// After clicks, typing and key presses.
        static let afterActions = Timing(minimum: 0.08, quiet: 0.15, maximum: 2.0)
        /// After opening a web address: pages take a while to start loading.
        static let afterOpeningURL = Timing(minimum: 0.5, quiet: 0.35, maximum: 5.0)
        /// After an app came to the front.
        static let afterOpeningApp = Timing(minimum: 0.2, quiet: 0.3, maximum: 3.0)
        /// After switching on accessibility for a Chromium or Electron app, while its tree fills in.
        static let afterEnablingAccessibility = Timing(minimum: 0.3, quiet: 0.25, maximum: 1.5)
    }

    struct Result {
        let seconds: TimeInterval
        let changes: Int
        /// False when the cap was reached while the interface was still changing.
        let settled: Bool
        /// False when no observer could be attached and only the fixed wait was used.
        let observed: Bool
    }

    static let notifications: [String] = [
        kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
        kAXFocusedUIElementChangedNotification, kAXValueChangedNotification, kAXTitleChangedNotification,
        kAXLayoutChangedNotification, kAXCreatedNotification, kAXUIElementDestroyedNotification,
        kAXSelectedChildrenChangedNotification, kAXSelectedTextChangedNotification, kAXRowCountChangedNotification,
        kAXMenuOpenedNotification, kAXMenuClosedNotification, "AXLoadComplete",
    ]

    /// Decides whether waiting is over. Times are seconds since the wait started; `lastChange` is nil
    /// when nothing has changed yet.
    static func isSettled(elapsed: TimeInterval, lastChange: TimeInterval?, timing: Timing) -> Bool {
        if elapsed >= timing.maximum { return true }
        if elapsed < timing.minimum { return false }
        return elapsed - (lastChange ?? 0) >= timing.quiet
    }

    /// Written by the observer callback on the main thread, read by the waiting task.
    private final class Activity: @unchecked Sendable {
        private let lock = NSLock()
        private var last: TimeInterval?
        private var count = 0

        func record() {
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock(); last = now; count += 1; lock.unlock()
        }

        func read() -> (last: TimeInterval?, count: Int) {
            lock.lock(); defer { lock.unlock() }
            return (last, count)
        }
    }

    private let activity = Activity()
    private var observer: AXObserver?
    private var observedPID: pid_t?
    /// Change count when `prepare()` ran, so changes caused by the actions themselves are counted.
    private var baseline: Int?

    /// Starts observing before actions run, so the changes they cause right away are not missed.
    func prepare() {
        _ = attachToFrontmost()
        baseline = activity.read().count
    }

    deinit { detach() }

    /// Waits for the frontmost app to settle. Follows a change of frontmost app while waiting.
    func wait(_ timing: Timing) async throws -> Result {
        defer { detach() }
        let start = ProcessInfo.processInfo.systemUptime
        var observed = attachToFrontmost()
        let before = baseline ?? activity.read().count
        baseline = nil
        var front = ScreenReader.frontmostPID()
        while true {
            try Task.checkCancellation()
            let now = ProcessInfo.processInfo.systemUptime
            // Another app came to the front (a link opened a browser, say): that is a change too.
            let pid = ScreenReader.frontmostPID()
            if pid != front {
                front = pid
                observed = attachToFrontmost() || observed
                activity.record()
            }
            let (last, count) = activity.read()
            let lastChange = last.map { max(0, $0 - start) }
            let elapsed = now - start
            if !observed {
                // Without notifications, the best we can do is the old fixed wait.
                if elapsed >= timing.minimum + timing.quiet {
                    return Result(seconds: elapsed, changes: 0, settled: true, observed: false)
                }
            } else if Self.isSettled(elapsed: elapsed, lastChange: count > before ? lastChange : nil, timing: timing) {
                return Result(seconds: elapsed, changes: count - before, settled: elapsed < timing.maximum, observed: true)
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /// Observes the frontmost app, unless it already is the observed one. Returns whether an observer is active.
    private func attachToFrontmost() -> Bool {
        guard let pid = ScreenReader.frontmostPID(), pid != getpid() else {
            detach()
            return false
        }
        if pid == observedPID, observer != nil { return true }
        detach()
        observedPID = pid
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            Unmanaged<Activity>.fromOpaque(refcon).takeUnretainedValue().record()
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return false }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(activity).toOpaque()
        var added = 0
        for name in Self.notifications where AXObserverAddNotification(created, app, name as CFString, refcon) == .success {
            added += 1
        }
        guard added > 0 else { return false }
        // The callbacks run on the main run loop; the app's main thread is idle while a task runs.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        observer = created
        return true
    }

    func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        observedPID = nil
    }
}
