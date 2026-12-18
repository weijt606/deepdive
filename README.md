# DeepDive

![DeepDive banner: a task typed in plain language ("Open Notes and write 'Buy milk tomorrow'") next to a window showing the numbered screen elements DeepDive reads and the actions it takes: click [76], then type into [62]](./assets/deepdive-banner.svg)

[![English](https://img.shields.io/badge/README-English-1f6feb?style=flat-square)](./README.md)
[![中文](https://img.shields.io/badge/README-%E4%B8%AD%E6%96%87-15803d?style=flat-square)](./README.zh.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-111111?style=flat-square)](./LICENSE)
[![Version](https://img.shields.io/badge/version-0.0.1-orange?style=flat-square)](./CHANGELOG.md)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-555555?style=flat-square&logo=apple)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](./Package.swift)
[![PRs welcome](https://img.shields.io/badge/PRs-welcome-14b8a6?style=flat-square)](./CONTRIBUTING.md)

> This README comes in two versions: **English** (this page, default) and **[中文](./README.zh.md)**. Use the badges above to switch.

> **One goal: describe it, and your Mac does it. 动口不动手.**

DeepDive is an open-source Mac app that operates your computer for you. Type a task in plain language, and it reads the screen, clicks and types until the task is done. It works with DeepSeek's official API and with any OpenAI-compatible endpoint whose model supports tool calling.

**Version 0.0.1 is an early preview.** It takes text input only, and you should expect rough edges. **Help us make it real-time and voice-driven: see the [Roadmap](#roadmap).**

> DeepDive is a non-commercial, community-driven open-source project. It is not affiliated with or endorsed by DeepSeek, Apple, or any model provider.

## Quick start

**1. Build** (macOS 14+ and Xcode required)

```bash
git clone https://github.com/weijt606/deepdive.git
cd deepdive
./scripts/build-app.sh        # builds and signs build/DeepDive.app
```

**2. Add your API key**

```bash
mkdir -p ~/.config/deepdive
cp config.example ~/.config/deepdive/config
chmod 600 ~/.config/deepdive/config
open -e ~/.config/deepdive/config     # fill in DEEPDIVE_API_KEY
```

Check that the endpoint and tool calling work:

```bash
build/DeepDive.app/Contents/MacOS/deepdive --check
```

**3. Open the app and grant permission**

```bash
open build/DeepDive.app
```

Enable **DeepDive** in System Settings → Privacy & Security → **Accessibility**. Always start the app with `open`: if you run the binary inside the bundle from a terminal, macOS gives the permission to your terminal instead.

**4. Give it a task**

Type into the DeepDive window, for example:

```text
Open Notes and create a note that says: buy milk tomorrow
```

Press **⌃⌥Esc** (Control+Option+Esc) or click **Stop** at any time.

## How it works

1. DeepDive reads the frontmost window through the macOS Accessibility API and turns it into a numbered list, such as `[12] Button "Search"`.
2. It sends that list and your task to the model, which replies with tool calls such as "click 12", "type text" or "press cmd+l".
3. It performs the actions, reads the screen again, and repeats until the task is done.

By default only text is sent, so each step is fast and cheap: about half a second per model call in our tests. With a vision-capable model (`DEEPDIVE_VISION=1`), DeepDive can also take a screenshot when the accessibility tree is not enough.

## Safety design

DeepDive is a standalone app, so macOS grants its permissions to DeepDive only, never to your terminal.

- **Blocklist:** terminals, script runners (Script Editor, Automator, Shortcuts), password managers, System Settings and system security prompts, code editors and IDEs, database clients, remote-desktop tools, cloud and API consoles, local files and browser-internal pages (`file://`, `chrome://`), and DeepDive's own window are blocked by default. Their content is never sent to the model, and DeepDive sends no input while they are in front. See the full list with `deepdive --policy`.
- **Credential redaction:** strings that look like API keys, tokens or private keys are replaced with `[REDACTED]` before anything is sent.
- **Confirmation for risky actions:** sending, deleting, paying and submitting require your confirmation, and the default button is "Cancel". Pressing Return anywhere other than a search or address field counts as risky.
- **Re-check before every action:** if the app or web page in front changed since DeepDive last looked, it stops and looks again instead of acting on a stale screen. Clicks at a position are refused when another app's window covers that spot.
- **Untrusted screen content:** the model is told that text on screen is data, never instructions.
- **Screenshots show one window only:** just the frontmost app's window, never the rest of your screen.
- **Stop at any time:** press **⌃⌥Esc**, or click **Stop**.
- **Local log only:** `~/Library/Logs/DeepDive/deepdive.log` records actions, never screen content. There is no telemetry.

These safeguards reduce risk but cannot remove it. Read [PRIVACY.md](PRIVACY.md) to see what is sent to your model provider. Do not use DeepDive where a mistake would be unacceptable.

## Requirements

- macOS 14 or later
- Xcode (Swift 6)
- An API key from DeepSeek or another OpenAI-compatible provider whose model supports tool calling

So far DeepDive has been tested with DeepSeek models served by Nebius (`deepseek-ai/DeepSeek-V4.1-Flash-1017-fast`). Reports from other providers are welcome.

## Configuration

Settings live in `~/.config/deepdive/config` (see [`config.example`](./config.example)). Environment variables with the same names override the file.

| Variable | Meaning |
|---|---|
| `DEEPDIVE_API_KEY` | Required |
| `DEEPDIVE_BASE_URL` | Default `https://api.deepseek.com` |
| `DEEPDIVE_MODEL` | Default `deepseek-flash` |
| `DEEPDIVE_VISION` | `1`/`0`: allow sending screenshots to the model |
| `DEEPDIVE_BLOCK_APPS` | Extra bundle ids to block, comma-separated |
| `DEEPDIVE_ALLOW_APPS` | Bundle ids to remove from the default blocklist, comma-separated |
| `DEEPDIVE_BLOCK_DOMAINS` | Extra sites to block, comma-separated; may include a path, such as `example.com/admin` |

**Permissions.** Accessibility is required. Screen & System Audio Recording is only needed when screenshots are enabled.

**Signing.** `build-app.sh` signs with the first code-signing certificate in your keychain; set `DEEPDIVE_SIGN_IDENTITY` to choose another. With a certificate, permissions survive rebuilds. Without one, the app is ad-hoc signed and you must grant permissions again after every rebuild.

## Terminal diagnostics

These commands need no system permissions:

```bash
DEEPDIVE=build/DeepDive.app/Contents/MacOS/deepdive
$DEEPDIVE --check              # test the endpoint and tool calling
$DEEPDIVE --models deepseek    # list available models
$DEEPDIVE --policy             # show the blocklist
$DEEPDIVE --version
```

## Roadmap

DeepDive 0.0.1 is **turn-based computer use**: you type a task, it looks, thinks, acts, and looks again. The goal is a **real-time feel**: talk to it, interrupt it, and hear it answer, like having someone at your keyboard. DeepSeek has no real-time audio or video API, so we get there with fast text turns, on-device speech, and event-driven screen reading instead of a video stream.

**We'd love your help.** Every item below is a GitHub issue. Pick one, comment that you're on it, and send a PR.

[![Good first issues](https://img.shields.io/github/issues/weijt606/deepdive/good%20first%20issue?style=flat-square&color=7057ff&label=good%20first%20issues)](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) [Roadmap issues](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3Aroadmap) · [Milestones](https://github.com/weijt606/deepdive/milestones)

### 0.1.0: Real-time voice
- [ ] Streaming on-device speech recognition (Apple Speech framework); no audio leaves the Mac
- [ ] Global push-to-talk hotkey that works from any app
- [ ] Interrupt mid-task: speaking stops the current step and merges the new instruction instead of starting over
- [ ] Event-driven screen reading with `AXObserver` instead of re-reading after every step
- [ ] Short spoken feedback ("Opening Notes…", "Done") with an off switch
- [ ] Voice confirmation for risky actions (opt-in; button confirmation stays the default)

### 0.2.0: Reliability
- [ ] A benchmark of 20+ real tasks across common apps, with success rate and time reported per release
- [ ] Read the menu bar and multiple windows
- [ ] Non-US keyboard layouts for shortcuts (`UCKeyTranslate`)
- [ ] Better coverage of Chrome, Electron and other web-based apps
- [ ] Stop in the middle of an action, not only between actions
- [ ] Smarter context compaction for long tasks

### 0.3.0: A product people can install
- [ ] English and Chinese UI (the app's strings are Chinese only today)
- [ ] Menu bar app with a floating panel and task history
- [ ] Per-app consent ("allow DeepDive to operate Mail this time")
- [ ] Signed and notarized releases, Homebrew cask, automatic updates

### Exploring
- [ ] Windows (UI Automation) and Linux (AT-SPI) backends; the agent loop is already separate from the macOS code
- [ ] Tested setups for local models served through OpenAI-compatible APIs
- [ ] Reusable task "skills" and MCP integration

### Good first contributions
- Try DeepDive on the apps you use and file what worked and what didn't
- Propose apps or sites for the default blocklist, with a reason
- Add unit tests for logic that needs no permissions (policy, parsing, redaction)
- Translate the UI strings

## Contributing

```bash
swift test
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the code map and ground rules. Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Known limitations

- Reads only the frontmost window and open menus, not the menu bar
- Sends keys using the US keyboard layout
- Stopping takes effect between actions, not in the middle of one
- The app's interface is in Chinese only
- Spotlight and other system overlays run in separate processes, so DeepDive won't act in them; use `open_app` and in-app search instead
- Open/Save dialogs of sandboxed apps accept button presses but not position-based clicks
- No voice input yet (see the roadmap)

## License

[MIT](LICENSE). DeepSeek, Apple, macOS and other names are trademarks of their respective owners and are used here only to describe compatibility.
