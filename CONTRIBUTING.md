# Contributing

Thanks for helping! A few ground rules keep DeepDive safe to use.

## Where to start

See the **Roadmap** in the [README](README.md#roadmap). Items under "Good first contributions" need no deep knowledge of the codebase. Before starting on a larger item, open an issue so we can agree on the approach and avoid duplicate work.

## Code map

| File | What it does |
|---|---|
| `Agent.swift` | The observe → decide → act loop and tool execution |
| `Tools.swift` | Tool definitions and the system prompt |
| `ScreenReader.swift` | Turns the accessibility tree into the text snapshot |
| `Input.swift` | Synthesized mouse and keyboard events |
| `Policy.swift` | Blocklist, credential redaction, risky-action detection |
| `LLMClient.swift` | OpenAI-compatible chat client and configuration |
| `AppUI.swift` | SwiftUI window, confirmations, log |
| `Screenshot.swift` | ScreenCaptureKit screenshots of the frontmost window only |
| `Stopper.swift` | Global stop hotkey |

## Development

```bash
swift test                    # unit tests (no permissions needed)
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
