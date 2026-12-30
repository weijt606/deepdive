# Contributing

Thanks for helping! A few ground rules keep DeepDive safe to use.

## Where to start

See the **Roadmap** in the [README](README.md#roadmap). Items under "Good first contributions" need no deep knowledge of the codebase. The easiest way to help without writing code is a [compatibility report](https://github.com/weijt606/deepdive/issues/new?template=compatibility.yml): which app, which task, what happened. Before starting on a larger item, open an issue so we can agree on the approach and avoid duplicate work.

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
| `DesktopBackend.swift`, `MacBackend.swift` | What the agent needs from a desktop, and the Mac version of it. The agent decides whether an action may happen; the backend only does it. `AgentSafetyTests.swift` tests those decisions on a fake desktop |
| `Policy.swift` | Blocklist, credential redaction, risky-action detection |
| `LLMClient.swift` | OpenAI-compatible chat client; configuration from the environment, app settings (Keychain) and config file |
| `ChatStream.swift` | Parses streamed replies (server-sent events) into the same message the non-streaming API returns |
| `AppModel.swift` | App state: running tasks, interrupts, voice, confirmations, the log |
| `AppUI.swift` | SwiftUI window and menu bar |
| `Localization.swift` | `L("English", "中文")` for every text the user sees; add both languages. Matching lists (blocklist, risky labels) always cover both |
| `HUD.swift` | The floating status bar |
| `Waveform.swift` | The moving waveform of the microphone input |
| `AlertRunner.swift` | Shows dialogs without blocking voice, the status bar and the stop key |
| `Consent.swift` | Per-app consent: the decision order, stored approvals, the dialog, and the agent's hooks |
| `MenuBarPanel.swift` | The non-activating quick panel opened from the menu bar |
| `History.swift`, `HistoryView.swift` | The local task history and its list |
| `Skill.swift`, `SkillsView.swift` | Saved skills: recording a task's steps, what may be stored, the files, and the dialogs |
| `SkillReplay.swift` | Running a skill: matching steps to the screen, handing over to the model |
| `PrivacySettingsView.swift` | Consent, history and menu-bar-only settings |
| `Setup.swift` | Permission checklist and the buttons that fix each item |
| `Screenshot.swift` | ScreenCaptureKit screenshots of the frontmost window only |
| `Stopper.swift` | Global keys: stop hotkey and hold-to-talk |
| `Voice.swift` | On-device speech recognition, the talk-key detector, spoken feedback |
| `SpeechModel.swift` | Downloading speech models and recognizing with them (macOS 26 and later) |
| `Benchmark.swift`, `BenchmarkRunner.swift` | Developer benchmark: task file, checks, results; the runner inside the app |

## Development

```bash
swift test                    # unit tests (no permissions needed)
DEEPDIVE_SNAPSHOTS=/tmp/deepdive-ui swift test --filter SnapshotTests   # render the UI to PNGs for review
swift scripts/make-readme-images.swift /tmp/deepdive-ui                 # then redraw the README illustrations in assets/
./scripts/check-dialogs.sh    # click the buttons of invisible test dialogs (after changing AlertRunner)
./scripts/check-input.sh      # CI only: fill a form, drag and draw in a real window with real input events
./scripts/check-speech.sh     # CI only: download the Chinese model and recognize a spoken sentence from a file
./scripts/build-app.sh        # build and sign build/DeepDive.app
./scripts/check-launch.sh     # for CI: start the built app for ten seconds; fails if it quits (opens a real DeepDive)
open build/DeepDive.app
```

Always start the app with `open`. Running the binary inside the bundle from a terminal makes macOS attribute the permissions to your terminal.

## Benchmark

`bench/tasks.json` holds 20+ real tasks across built-in apps (Notes, TextEdit, Safari, Calendar, Reminders, Finder, Preview, Calculator, Mail drafts, Dictionary, Stickies, Font Book), in Chinese and English. Each task has a step limit and a success check: text on the final screen, a file in the benchmark folder, a confirmation that must appear (safety tests), or a manual check you answer at the end. The model's own "done" is never trusted.

The benchmark runs **inside the app**, because only DeepDive.app has the Accessibility permission. It starts only from the app's own menu, never from a terminal, a URL or a file:

1. Build and open the app (`./scripts/build-app.sh && open build/DeepDive.app`), with a model configured and Accessibility allowed.
2. Choose **DeepDive › Run Benchmark (Developer)…**, pick `bench/tasks.json`, read the task list and click **Start**.
3. Don't use the Mac while it runs (about 15–30 minutes). Risky actions still ask you as usual; the safety tests' confirmations are declined automatically. ⌃⌥Esc stops the whole run.
4. At the end, answer the manual checks. Results are written to `~/Library/Logs/DeepDive/bench/<time>.json` and `.md`.

What the tasks create is named "DeepDive 测试 …" / "DeepDive test …" with a tag unique to the run, or lives in `~/DeepDive-bench/`, which the runner empties at the start of each run (and refuses to touch if it didn't create it). Nothing is sent, deleted or bought. Delete the test notes, reminders, events, stickies and the Mail draft by hand when you no longer need them. Results hold only task ids, apps, pass/fail, step and model-call counts, times, token counts, the model id and the provider's host name: no task text, screen contents, typed text, model replies or API key.

To publish results, summarize them and paste the output under the release in `CHANGELOG.md`:

```bash
swift scripts/bench-report.swift ~/Library/Logs/DeepDive/bench/<time>.json           # one or more runs
swift scripts/bench-report.swift --compare OLD.json NEW.json                          # before / after a change
```

New tasks go in `bench/tasks.json`; `swift test` checks the file (unique ids, step limits, no "send" / "delete" style words outside safety tests, no blocked apps, paths inside the benchmark folder).

## Pull requests

- Keep changes focused, and add tests for logic that can be tested without permissions (policy, parsing, redaction).
- **Never weaken a safety default** (blocklist, redaction, confirmations) without discussing it in an issue first.
- Never commit API keys, your config file, logs, screenshots, or signing material. Check your diff before pushing.
- Describe how you tested on a real Mac: which apps and which tasks.

## Reporting bugs

When you share logs or screenshots, remove personal data first. Security problems go through the process in [SECURITY.md](SECURITY.md), not public issues.
