# Contributing

Thanks for helping! A few ground rules keep DeepDive safe to use.

## Where to start

See the **Roadmap** in the [README](README.md#roadmap). Items under "Good first contributions" need no deep knowledge of the codebase. Before starting on a larger item, open an issue so we can agree on the approach and avoid duplicate work.

## Code map

| File | What it does |
|---|---|
| `Agent.swift` | The observe → decide → act loop and tool execution |
| `Tools.swift` | Tool definitions and the system prompt |
| `Context.swift` | Token estimates, the context budget and compaction of long conversations |
| `ScreenReader.swift` | Turns the accessibility tree into the text snapshot: focused window, panels, open menus, menu bar, other windows |
| `SnapshotFormat.swift` | The testable parts of the snapshot: menu bar and window lines, time and element budgets, Chromium/Electron detection |
| `SettingsView.swift` | Model & API settings panel, provider presets, connection test |
| `UISettle.swift` | Waits until the frontmost app stops changing (`AXObserver`) before the next snapshot |
| `Input.swift` | Synthesized mouse and keyboard events |
| `Policy.swift` | Blocklist, credential redaction, risky-action detection |
| `LLMClient.swift` | OpenAI-compatible chat client; configuration from the environment, app settings (Keychain) and config file |
| `ChatStream.swift` | Parses streamed replies (server-sent events) into the same message the non-streaming API returns |
| `AppModel.swift` | App state: running tasks, interrupts, voice, confirmations, the log |
| `AppUI.swift` | SwiftUI window and menu bar |
| `HUD.swift` | The floating status bar |
| `Consent.swift` | Per-app consent: the decision order, stored approvals, the dialog, and the agent's hooks |
| `MenuBarPanel.swift` | The non-activating quick panel opened from the menu bar |
| `History.swift`, `HistoryView.swift` | The local task history and its list |
| `PrivacySettingsView.swift` | Consent, history and menu-bar-only settings |
| `Setup.swift` | Permission checklist and the buttons that fix each item |
| `Screenshot.swift` | ScreenCaptureKit screenshots of the frontmost window only |
| `Stopper.swift` | Global keys: stop hotkey and hold-to-talk |
| `Voice.swift` | On-device speech recognition, the talk-key detector, spoken feedback |

## Development

```bash
swift test                    # unit tests (no permissions needed)
DEEPDIVE_SNAPSHOTS=/tmp/deepdive-ui swift test --filter SnapshotTests   # render the UI to PNGs for review
swift scripts/make-readme-images.swift /tmp/deepdive-ui                 # then redraw the README illustrations in assets/
./scripts/build-app.sh        # build and sign build/DeepDive.app
open build/DeepDive.app
```

Always start the app with `open`. Running the binary inside the bundle from a terminal makes macOS attribute the permissions to your terminal.

## Pull requests

- Keep changes focused, and add tests for logic that can be tested without permissions (policy, parsing, redaction).
- **Never weaken a safety default** (blocklist, redaction, confirmations) without discussing it in an issue first.
- Never commit API keys, your config file, logs, screenshots, or signing material. Check your diff before pushing.
- Describe how you tested on a real Mac: which apps and which tasks.

## Reporting bugs

When you share logs or screenshots, remove personal data first. Security problems go through the process in [SECURITY.md](SECURITY.md), not public issues.
