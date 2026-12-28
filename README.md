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

**DeepDive is an early preview**, so expect rough edges. Type a task, or hold the right Option key and say it: speech is recognized on your Mac. **Help us make it feel real-time: see the [Roadmap](#roadmap).**

> DeepDive is a non-commercial, community-driven open-source project. It is not affiliated with or endorsed by DeepSeek, Apple, or any model provider.

## Quick start

**1. Download or build**

Download `DeepDive-<version>.zip` from the [latest release](https://github.com/weijt606/deepdive/releases/latest), unzip it and move `DeepDive.app` to Applications. Release builds run on Apple silicon and Intel but are **not notarized** (there is no Apple Developer ID yet): the first time you open it, macOS blocks it. Go to System Settings → Privacy & Security and click **Open Anyway**. You can compare the zip with the `.sha256` file on the release page.

Or build it yourself (macOS 14+ and Xcode required):

```bash
git clone https://github.com/weijt606/deepdive.git
cd deepdive
./scripts/build-app.sh        # builds and signs build/DeepDive.app
```

**2. Open the app and add your API key**

```bash
open build/DeepDive.app       # or open DeepDive from Applications
```

On first start, DeepDive opens **Model & API settings**: pick a provider (DeepSeek, Nebius or any OpenAI-compatible endpoint), paste your API key, click **Test connection**, then **Save**. Each provider has a link to the page where you create a key. The key is stored in the macOS Keychain. You can reopen the settings with ⌘, or by clicking the model name at the top of the window.

<details>
<summary>Prefer a config file? (command-line users)</summary>

```bash
mkdir -p ~/.config/deepdive
cp config.example ~/.config/deepdive/config
chmod 600 ~/.config/deepdive/config
open -e ~/.config/deepdive/config     # fill in DEEPDIVE_API_KEY
build/DeepDive.app/Contents/MacOS/deepdive --check    # test the endpoint and tool calling
```

The config file is used until you save settings in the app. Environment variables override both.
</details>

**3. Grant permission**

The window shows a **setup checklist**: each missing permission has a button that grants it or opens the right settings page. **Accessibility** is required; Microphone, Speech Recognition and the on-device speech model are needed for voice. Always start the app with `open`: if you run the binary inside the bundle from a terminal, macOS gives the permission to your terminal instead.

**4. Give it a task**

Type into the DeepDive window, for example:

```text
Open Notes and create a note that says: buy milk tomorrow
```

Press **⌃⌥Esc** (Control+Option+Esc) or click **Stop** at any time.

**5. Or just say it**

In any app, **hold the right Option key**, say the task, and let go. A floating status bar at the top of the screen shows a live level meter and what DeepDive heard; when you release the key, the task runs. You can also click 🎙 in the DeepDive window or use the menu bar icon.

- Pick the recognition language from the 🌐 menu at the top of the window (Mandarin, Taiwanese Mandarin, Cantonese, English).
- The status bar stays with you while the task runs, in whatever app you are in: thinking (with the model's reply as it arrives), the current step, waiting for your confirmation, done, or what went wrong. Press **⌃⌥Esc** to stop.

- Speech is recognized **on your Mac only**. DeepDive refuses to record if your Mac has no on-device model for the language. On macOS 26 and later, click **Download** in the setup list of the DeepDive window; the model comes from Apple. On older versions, turn on Dictation in System Settings → Keyboard and choose the language. Check with `deepdive --voice`.
- macOS asks for **Microphone** and **Speech Recognition** permission the first time.
- **Interrupt at any time:** hold the key while a task is running, and DeepDive stops and listens. Say the new instruction (for example "no, put it in Reminders instead") and it continues from there. Typing into the window while a task runs works the same way.
- **DeepDive answers in text, on the screen,** and makes no sound: what it is doing while it works, then its reply, which stays up long enough to read (⌃⌥Esc closes it; a very long one is cut there, and the window has all of it). If you also want to hear short fixed phrases ("On it", "Done", "Please confirm"), set `DEEPDIVE_SPEAK=auto` and pick a voice in the ⋯ menu under **Reply Voice**. Replies and screen content are never read aloud.

### The app at a glance

![The API settings panel, and the status bar while DeepDive listens, acts, waits for confirmation and finishes](./assets/app-at-a-glance.en.png)

<sub>Rendered from the app's views with sample data.</sub>

- **Window:** status and language at the top, the setup checklist when something is missing, the conversation (your tasks, each step, the result), and an input bar with a microphone button. While a task runs, typing a new instruction interrupts it.
- **Status bar:** a click-through bar at the top centre of the screen, where DeepDive also answers you. It never takes focus or clicks, and it is never part of a screenshot sent to the model.
- **Menu bar icon:** shows whether DeepDive is ready, listening or working, and lets you start talking, stop a task or reopen the window. Closing the window keeps DeepDive running in the menu bar.
- **Quick panel:** choose **Quick Panel** in the menu bar menu for a small floating panel with a task field, the microphone, the current step, a stop button and your latest tasks. It never takes the app you are in out of the front: it has keyboard focus only while you type, and gives it back before the task starts. To run DeepDive from the menu bar only, without a Dock icon, turn on **Show only in the menu bar** in **Privacy & Safety** (in the ⋯ menu or the menu bar menu).
- **Task history:** **Task History** lists past tasks with how each ended, when, how long it took and how many steps. It is stored only on your Mac, without screen content, model answers or text typed for you. Clear it with **Clear History**, or turn it off in **Privacy & Safety**.
- **Skills:** after a task finishes, **Save as Skill…** keeps its steps. Run it again from **Skills…** with new text, or rename it there. Steps that fit the screen run without the model; if one does not fit, the model takes over. Confirmations are asked as usual.

## How it works

![You give a task; DeepDive reads the numbered elements of the frontmost window; the model replies with actions such as click [76] and type into [62]](./assets/how-it-works.en.png)

1. DeepDive reads the frontmost window through the macOS Accessibility API and turns it into a numbered list, such as `[12] Button "Search"`. The list also has one line with the app's menu bar menus (File, Edit, …) and one with its other windows, which the model can bring to the front; small panels and dialogs of the app are read along with the window. Chromium browsers and Electron apps are asked to expose their full accessibility tree. Very large windows and pages are read up to a time and element limit, so one step never stalls.
2. It sends that list and your task to the model, which replies with tool calls such as "click 12", "type text" or "press cmd+l".
3. It performs the actions, reads the screen again, and repeats until the task is done.

Voice is turned into text on your Mac before step 1, so the model only ever sees text. By default only text is sent, so each step is fast and cheap: about half a second per model call in our tests. With a vision-capable model (`DEEPDIVE_VISION=1`), DeepDive can also take a screenshot when the accessibility tree is not enough.

## Safety design

DeepDive is a standalone app, so macOS grants its permissions to DeepDive only, never to your terminal.

- **Per-app consent:** before DeepDive reads or operates an app for the first time, it asks "Allow DeepDive to operate “Mail”?" with **Don't Allow** (the default button), **Allow for 8 Hours** (ends earlier when DeepDive quits) and **Always Allow**. Nothing from the app is read or sent to the model before you allow it. "Always" approvals are kept on your Mac by bundle id; review and remove them, and end the 8-hour ones, in **Privacy & Safety**. Consent always needs a click, also for spoken tasks. Blocked apps are never offered, whatever you allowed before.
- **Blocklist:** terminals, script runners (Script Editor, Automator, Shortcuts), password managers and crypto wallets, System Settings and system security prompts, code editors and IDEs, database clients, Docker Desktop, remote-desktop tools and iPhone Mirroring, Find My and Migration Assistant, cloud and API consoles, password-manager web vaults, account-security and token pages, local files and browser-internal pages (`file://`, `chrome://`), and DeepDive's own window are blocked by default. Their content is never sent to the model, and DeepDive sends no input while they are in front. See the full list with `deepdive --policy`.
- **Credential redaction:** strings that look like API keys, tokens or private keys are replaced with `[REDACTED]` before anything is sent.
- **Confirmation for risky actions:** sending, deleting, paying and submitting require your confirmation, and the default button is "Cancel". Pressing Return anywhere other than a search or address field counts as risky.
- **Re-check before every action:** if the app or web page in front changed since DeepDive last looked, it stops and looks again instead of acting on a stale screen. Clicks at a position are refused when another app's window covers that spot.
- **Untrusted screen content:** the model is told that text on screen is data, never instructions.
- **Screenshots show one window only:** just the frontmost app's window, never the rest of your screen.
- **Stop at any time:** press **⌃⌥Esc**, or click **Stop**. It takes effect right away, also in the middle of an action: a model reply still arriving, a long piece of typing, a scroll, or a wait for an app or page. No key or mouse button is left held down, and text that was cut off is never followed by its Return.
- **Voice stays on your Mac:** recognition is on-device only, recordings are never saved or sent, and only the transcript goes to the model, just like a typed task.
- **Local log only:** `~/Library/Logs/DeepDive/deepdive.log` keeps your tasks and the actions taken, including the labels of what was clicked, with secrets redacted. Text typed for you is logged only as its length; the model's reasoning, questions and summaries and raw API replies are left out. There is no telemetry.
- **The API key goes to one address only:** https, or http only to this Mac (`localhost`), whichever way it was configured. A redirect to another server is not followed.
- **Asks before opening an unknown site:** opening a site you did not name in your task (even the site already open, since its page could be the one asking; a short search on Google, Bing or Baidu is fine), opening files in Finder (double-click or Open), dragging anything in Finder, and launcher shortcuts such as ⌘Space or ⌥Space need your confirmation. Typing stops if another app comes to the front.

These safeguards reduce risk but cannot remove it. Read [PRIVACY.md](PRIVACY.md) to see what is sent to your model provider. Do not use DeepDive where a mistake would be unacceptable.

## Requirements

- macOS 14 or later. Development and testing so far: macOS 27 on an Apple silicon Mac; reports from older versions are welcome
- A Mac with Apple silicon or Intel: `build-app.sh` builds for the Mac it runs on
- Xcode (Swift 6) to build
- An internet connection and an API key from DeepSeek or another OpenAI-compatible provider whose model supports tool calling
- For voice (optional): a microphone, and an on-device speech model for your language: DeepDive downloads it on macOS 26 and later, older versions install it through System Settings → Keyboard → Dictation. macOS offers on-device models on Apple silicon Macs; on Intel Macs they may be missing, and voice is then unavailable: DeepDive never falls back to server recognition. Run `deepdive --voice` to check your Mac

### Tested setups

| Provider | Model | `deepdive --check` | Screenshots | Seconds per step | Notes |
|---|---|---|---|---|---|
| Nebius Token Factory | `deepseek-ai/DeepSeek-V4.1-Flash-1017-fast` | ✓ | ✓ | 6–10 | Used for development |
| LM Studio on this Mac (MLX) | `qwen3.5-9b-mlx` | ✓ (4–7 s) | off | about 14 | Picked the right element in sample steps; no long real tasks yet. The model takes about 6 GB of memory |
| DeepSeek official API | `deepseek-flash` | not yet tested | | | Default preset |
| Ollama | | not yet tested | | | Preset available; pull a model with tool calling, for example `ollama pull qwen3:8b` |

Seconds per step are rough: one model call with a typical screen, measured on an Apple silicon Mac. Local models need no API key: choose LM Studio or Ollama in the settings panel (⌘,), start the server there first, and pick a model that supports tool calling. Small local models make more mistakes than DeepSeek on longer tasks.

Please add your results through the [compatibility reports issue](https://github.com/weijt606/deepdive/issues/5): provider, model, `--check` result, whether screenshots work, seconds per step and any quirks. Never paste an API key.

## Configuration

The model, address and API key are easiest to set in the app (⌘,). Everything else, and the model settings for command-line use, live in `~/.config/deepdive/config` (see [`config.example`](./config.example)). For the model settings, environment variables win, then the settings saved in the app, then the config file.

| Variable | Meaning |
|---|---|
| `DEEPDIVE_API_KEY` | Required |
| `DEEPDIVE_BASE_URL` | Default `https://api.deepseek.com` |
| `DEEPDIVE_MODEL` | Default `deepseek-flash` |
| `DEEPDIVE_VISION` | `1`/`0`: allow sending screenshots to the model |
| `DEEPDIVE_STREAM` | `0` turns off streamed replies (default on). DeepDive falls back to plain replies by itself when a provider doesn't support streaming |
| `DEEPDIVE_CONTEXT_TOKENS` | Prompt tokens a conversation may use, such as `64000` or `32k` (default `64000`). Before a request would pass 75% of it, older steps are folded into a short "progress so far" note; the task, the latest screen and the last few steps are kept. Token use per request is written to the log |
| `DEEPDIVE_BLOCK_APPS` | Extra bundle ids to block, comma-separated |
| `DEEPDIVE_ALLOW_APPS` | Bundle ids to remove from the default blocklist, comma-separated |
| `DEEPDIVE_BLOCK_DOMAINS` | Extra sites to block, comma-separated; may include a path, such as `example.com/admin` |
| `DEEPDIVE_VOICE` | `1`/`0`: voice input (default on) |
| `DEEPDIVE_VOICE_LANG` | Recognition language, such as `zh-CN` or `en-US`. Default: your system language. The 🌐 menu in the window overrides it and is remembered; its "reset" entry goes back to this setting |
| `DEEPDIVE_TALK_KEY` | Hold-to-talk key: `right_option` (default), `right_command` or `off` |
| `DEEPDIVE_SPEAK` | Short spoken phrases in addition to the text on the screen: `off` (default), `auto` (only for spoken tasks) or `on` |
| `DEEPDIVE_VOICE_CONFIRM` | `1` lets you confirm a risky action in a spoken task by saying "yes" / "确认". Off by default. The dialog is still shown; you have eight seconds to answer (five after a spoken prompt), and silence, unclear speech or any other answer cancels. The microphone hears any sound, so a video saying "yes" would count: leave this off if audio is playing |

**Permissions.** Accessibility is required. Microphone and Speech Recognition are only needed for voice. Screen & System Audio Recording is only needed when screenshots are enabled; without it, DeepDive does not offer the screenshot tools to the model.

**Signing.** `build-app.sh` signs with the first code-signing certificate in your keychain; set `DEEPDIVE_SIGN_IDENTITY` to choose another. With a certificate, permissions survive rebuilds. Without one, the app is ad-hoc signed and you must grant permissions again after every rebuild, and macOS asks once whether the rebuilt app may read the API key saved in the Keychain (choose "Always Allow").

## Terminal diagnostics

These commands need no system permissions:

```bash
DEEPDIVE=build/DeepDive.app/Contents/MacOS/deepdive
$DEEPDIVE --check              # test the endpoint and tool calling
$DEEPDIVE --models deepseek    # list available models
$DEEPDIVE --policy             # show the blocklist
$DEEPDIVE --voice              # show voice settings and check the on-device model
$DEEPDIVE --version
```

## Roadmap

DeepDive is **turn-based computer use**: you type or say a task, it looks, thinks, acts, and looks again. The goal is a **real-time feel**: talk to it, interrupt it, and hear it answer, like having someone at your keyboard. DeepSeek has no real-time audio or video API, so we get there with fast text turns, on-device speech, and event-driven screen reading instead of a video stream.

**We'd love your help.** Every item below is a GitHub issue. Pick one, comment that you're on it, and send a PR.

[![Good first issues](https://img.shields.io/github/issues/weijt606/deepdive/good%20first%20issue?style=flat-square&color=7057ff&label=good%20first%20issues)](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) [Roadmap issues](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3Aroadmap) · [Milestones](https://github.com/weijt606/deepdive/milestones)

### 0.1.0: Real-time voice
- [x] Streaming on-device speech recognition (Apple Speech framework); no audio leaves the Mac
- [x] Global push-to-talk hotkey that works from any app
- [x] Interrupt mid-task: speaking stops the current step and merges the new instruction instead of starting over
- [x] Wait for the interface to settle with `AXObserver` instead of fixed sleeps ([#10](https://github.com/weijt606/deepdive/issues/10)); refreshing only the changed part of the screen is still open
- [x] Replies as text on the screen; short spoken phrases ("On it", "Done") are opt-in
- [x] Voice confirmation for risky actions (opt-in; button confirmation stays the default)

### 0.2.0: Reliability
- [ ] A benchmark of 20+ real tasks across common apps, with success rate and time reported per release: harness ready ([#12](https://github.com/weijt606/deepdive/issues/12), see [CONTRIBUTING](CONTRIBUTING.md#benchmark)), first results pending
- [ ] Read the menu bar and multiple windows
- [x] Non-US keyboard layouts for shortcuts (`UCKeyTranslate`, [#14](https://github.com/weijt606/deepdive/issues/14))
- [x] Drag and drop, sliders and drawing on a canvas ([#55](https://github.com/weijt606/deepdive/issues/55)); whole forms in one action, read back afterwards ([#56](https://github.com/weijt606/deepdive/issues/56))
- [ ] Better coverage of Chrome, Electron and other web-based apps
- [x] Stream the model's reply and show it in the status bar as it arrives ([#28](https://github.com/weijt606/deepdive/issues/28))
- [x] Stop in the middle of an action, not only between actions ([#16](https://github.com/weijt606/deepdive/issues/16))
- [x] Smarter context compaction for long tasks ([#17](https://github.com/weijt606/deepdive/issues/17)): progress notes, only the latest screenshot kept, token tracking against a budget

### 0.3.0: A product people can install
- [x] English and Chinese UI, following the macOS language
- [x] Menu bar app with a floating panel and task history ([#18](https://github.com/weijt606/deepdive/issues/18))
- [x] Per-app consent ("allow DeepDive to operate Mail this time") ([#19](https://github.com/weijt606/deepdive/issues/19))
- [ ] Signed and notarized releases, Homebrew cask, automatic updates (unsigned release builds are available now)

### Exploring
- [ ] Windows (UI Automation) and Linux (AT-SPI) backends; the agent loop is already separate from the macOS code
- [x] Tested setups for local models served through OpenAI-compatible APIs (LM Studio; Ollama preset)
- [ ] MCP integration, and starting skills by voice ([#22](https://github.com/weijt606/deepdive/issues/22)); saving and running skills is in

### Good first contributions
- Try DeepDive on the apps you use and file what worked and what didn't with a [compatibility report](https://github.com/weijt606/deepdive/issues/new?template=compatibility.yml)
- Propose apps or sites for the default blocklist, with a reason
- Add unit tests for logic that needs no permissions (policy, parsing, redaction)
- Translate the UI strings

## Contributing

```bash
swift test
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for the code map and ground rules. Report security issues privately as described in [SECURITY.md](SECURITY.md).

## Known limitations

- Reads the frontmost app only: its focused window, small panels and dialogs, open menus and the names of its menu bar menus. Its other windows are listed by title and are read once brought to the front
- Very large windows and web pages are read only up to a limit (about 2.5 seconds or 350 elements); the model is told and can scroll
- In Chrome, Edge, Brave, Arc, Vivaldi, Opera and Electron apps, DeepDive turns on `AXEnhancedUserInterface` while a task runs, so these apps expose their full interface. Window animations and window-manager tools can misbehave in them until the task ends
- Shortcuts are matched to the keys of the active keyboard layout without Shift or Option; a character that needs Shift there (such as `?`) has to be given as its base key plus `shift`
- The interface is in English or Chinese, following your macOS language order. To choose one for DeepDive only: System Settings → General → Language & Region → Applications
- Spotlight and other system overlays run in separate processes, so DeepDive won't act in them; use `open_app` and in-app search instead
- Open/Save dialogs of sandboxed apps accept button presses but not position-based clicks
- Voice needs an on-device speech model for your language; there is no cloud fallback by design
- Actions start once the model's whole reply has arrived, not as soon as each tool call is complete

## License

[MIT](LICENSE). DeepSeek, Apple, macOS and other names are trademarks of their respective owners and are used here only to describe compatibility.
