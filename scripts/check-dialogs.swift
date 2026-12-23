import AppKit

// Run with scripts/check-dialogs.sh. Clicks are posted into this process's own event queue; the windows are
// transparent and the app is never activated, so nothing shows up on the screen.

@MainActor func makeAlert() -> NSAlert {
    let alert = NSAlert()
    alert.messageText = "Test"
    alert.accessoryView = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
    alert.addButton(withTitle: "Answer")
    alert.addButton(withTitle: "Skip")
    alert.window.alphaValue = 0
    // Transparent windows still catch the real mouse: keep it out of the test, and the test out of its way.
    alert.window.ignoresMouseEvents = true
    return alert
}

/// Presses and releases like a person: once the dialog is up, and the release comes a moment later.
@MainActor func click(_ button: NSButton) async {
    // The first dialog can take a while on a busy machine. One that never opens runs into the limit of `check`.
    while button.window == nil || NSApp.modalWindow !== button.window { try? await Task.sleep(nanoseconds: 20_000_000) }
    for (type, delay) in [(NSEvent.EventType.leftMouseDown, 0.3), (.leftMouseUp, 0.38)] {
        let timer = Timer(timeInterval: delay + .random(in: 0...0.02), repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let window = button.window else { return }
                let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                else { return }
                NSApp.postEvent(event, atStart: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

@MainActor func check(_ name: String, expect: NSApplication.ModalResponse, _ body: (NSAlert, AlertRunner, Task<NSApplication.ModalResponse, Never>) async -> Void) async {
    let alert = makeAlert()
    let runner = AlertRunner(alert)
    let task = Task { @MainActor in await runner.run(onCancel: .stop) }
    let limit = Task { @MainActor in
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if !Task.isCancelled { print("FAILED: \(name): the dialog did not close"); exit(1) }
    }
    await body(alert, runner, task)
    let got = await task.value
    limit.cancel()
    guard got == expect else { print("FAILED: \(name): got \(got.rawValue)"); exit(1) }
    print("ok: \(name)")
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    for round in 1...8 {
        await check("click Answer \(round)", expect: .alertFirstButtonReturn) { alert, _, _ in await click(alert.buttons[0]) }
        await check("click Skip \(round)", expect: .alertSecondButtonReturn) { alert, _, _ in await click(alert.buttons[1]) }
    }
    await check("stop while open", expect: .stop) { _, _, task in
        try? await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
    }
    await check("stop before it opens", expect: .stop) { _, _, task in task.cancel() }
    await check("spoken answer, first one counts", expect: .alertFirstButtonReturn) { _, runner, _ in
        try? await Task.sleep(nanoseconds: 300_000_000)
        runner.press(.alertFirstButtonReturn)
        runner.press(.alertSecondButtonReturn)
    }
    print("All dialog checks passed")
    exit(0)
}
app.run()
