import AppKit

/// Shows an alert with AppKit's own modal loop while main-actor tasks keep running, so the status bar
/// updates, voice recognition and the stop key still work.
///
/// The loop must not start inside a main-actor task: that would block all others until the dialog closes.
/// It starts from a run loop block instead. (Polling `runModalSession` between sleeps is not an option:
/// the button's tracking loop and the poll compete for events, and most mouse clicks are lost.)
@MainActor
final class AlertRunner {
    private let alert: NSAlert
    private var pressed: NSApplication.ModalResponse?
    private var closed = false

    init(_ alert: NSAlert) {
        self.alert = alert
    }

    /// Returns the button the user clicked, or else what `press` was given. Cancelling the task
    /// closes the dialog with `onCancel`.
    func run(onCancel: NSApplication.ModalResponse) async -> NSApplication.ModalResponse {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Default mode only: wait for an open menu or another dialog to close first.
                RunLoop.main.perform(inModes: [.default]) {
                    MainActor.assumeIsolated {
                        let response = self.pressed == nil ? self.alert.runModal() : .abort
                        self.closed = true
                        self.alert.window.orderOut(nil)
                        // A real click wins over a spoken answer that arrived at the same moment.
                        continuation.resume(returning: response == .abort ? self.pressed ?? onCancel : response)
                    }
                }
                // Wakes the run loop: the block above does not do that by itself.
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        } onCancel: {
            Task { @MainActor in self.press(onCancel) }
        }
    }

    /// Closes the dialog as if this button was clicked. Only the first call counts.
    func press(_ button: NSApplication.ModalResponse) {
        guard !closed, pressed == nil else { return }
        pressed = button
        Task { @MainActor in
            // The loop may not have started yet, or another dialog may be on top of this one.
            while !closed {
                if NSApp.modalWindow === alert.window { NSApp.abortModal() }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
    }
}
