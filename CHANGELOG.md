# Changelog

## Unreleased

- Drag and draw (#55): the agent can drag an element onto another, set a slider and, with screenshots on, draw strokes on a canvas or whiteboard. Dragging in Finder and onto anything with a risky label asks first; nothing starts or ends on another app's window; stopping releases the mouse button, and a dragged item goes back to where it was
- Forms (#56): several text fields are filled in one action and read back afterwards, so the model learns which ones show something else. A field is typed into only once it really has the focus. Password fields are refused and nothing is submitted
- Voice in more languages without a detour (#57): on macOS 26 and later, DeepDive downloads a missing on-device speech model itself, with a **Download** button and progress in the setup list. Languages that already have a Dictation model work as before, and speech is still recognized only on this Mac
- Save a finished task as a skill (#22): **Save as Skill…** below the task shows the steps by role and label before anything is stored. Typed texts become named parameters and are never stored; steps that depended on screen content (links, rows, text, page tabs, recent files, addresses with a query) are left to the model. Skills are readable JSON files in `~/Library/Application Support/DeepDive/skills/`, listed under **Skills…**
- Run a skill from **Skills…** (#22): each step is matched against the live screen by app, page, role and label and, if all fit, runs without the model. At the first step that does not fit, the model takes over with the skill as a hint. Every check applies as usual: a skill approves nothing, steps that asked when recorded ask again, a site named only in the skill asks, and declining ends the skill
- Rename a skill with the pencil in **Skills…** (#47)
- The model sees which menu items have a check mark, such as Format → Font → Bold, so it does not switch off what is already on; a skill leaves a menu item that is already checked to the model (#45)
- The agent reaches the Mac only through a `DesktopBackend` protocol (#21), with no change in behaviour. Its safety rules (blocklist, re-checks, confirmations, consent) are now tested end to end on a fake desktop

## 0.1.1 (2026-12-24)

Asks before it touches a new app, speaks English, and fixes a missing confirmation in 0.1.0. Includes everything listed under 0.1.0 in the changelog.

- The interface is in English or Chinese (#1), following the macOS language order or the per-app language in System Settings; permission prompts are translated too. The blocklist, risky labels and spoken confirmation keep covering both languages
- Fixed: mouse clicks on the buttons of DeepDive's dialogs (questions, confirmations, per-app consent) were often ignored
- Voice: the first words are no longer cut off as easily. The recognizer and audio system are loaded at launch, the microphone turns on 0.15 s after the talk key goes down (was 0.25 s), and the status bar says "Listening" only once sound arrives. The log records how long the microphone took
- Fewer dialogs: a short search on Google, Bing or Baidu opens without asking (only the plain results page, never with anything that looks like a credential), and the model can open Finder directly instead of through Spotlight
- DeepDive answers in text on the screen instead of speaking. The status bar is now at the top centre; it shows what the model says about the current step, and at the end its whole reply (up to ten lines) for as long as it takes to read (⌃⌥Esc closes it)
- Spoken phrases are off by default. `DEEPDIVE_SPEAK=auto` turns them on, now in a calmer, male voice when one is installed; pick another in the ⋯ menu under Reply Voice
- Voice confirmation (`DEEPDIVE_VOICE_CONFIRM=1`) works without spoken phrases: the prompt is on the screen and DeepDive listens for up to eight seconds
- The status bar shows a moving waveform of the microphone input, also while a spoken confirmation is heard (five bars with Reduce Motion on)
- Security fixes after a second audit:
  - Clicking a menu item is judged like its keyboard shortcut: File → Move to Trash (⌘⌫), Open (⌘O in Finder) and launcher items ask first, as do items in the Open With, Services and Quick Actions submenus; "trash" / "废纸篓" labels count as risky
  - Other windows whose pages could not be checked in time are listed without title or id (they were listed before)
  - History and bookmark menus are not read, so page titles of blocked sites in them are not sent
  - The release build job has read-only access and no stored credentials; a separate job creates the draft release. Tags are checked out as tags
  - SECURITY.md lists known limits: unauthenticated local model servers, settings any program of the user can change
- Per-app consent (#19): before DeepDive reads or operates an app for the first time (before reading the screen, and before `open_app`), it asks "Allow DeepDive to operate …?" with Don't Allow (default) / Allow for 8 Hours (or until DeepDive quits) / Always Allow. Nothing from the app is read or sent to the model before you allow it, and every action re-checks it. "Always" approvals are stored by bundle id and can be reviewed and removed in the new Privacy & Safety settings, where consent can also be turned off. The blocklist always wins, and consent cannot be given by voice
- Menu bar quick panel (#18): a non-activating floating panel with a task field, microphone, progress, stop button and recent tasks. It has keyboard focus only while you type and hands it back before the task starts; while it has keyboard focus, DeepDive sends no input. Optional menu-bar-only mode without a Dock icon
- Local task history (#18): task text (redacted), result, time, duration and step count, never screen content, model answers or typed text; at most 200 entries, with Clear History and an off switch
- Benchmark harness (#12): 25 repeatable tasks in `bench/tasks.json` (Chinese and English, built-in apps, safety tests that must ask for confirmation), run inside the app from the menu **Run Benchmark (Developer)…** after listing every task for confirmation. Results (success, steps, model calls, time, tokens; no screen or typed text) go to `~/Library/Logs/DeepDive/bench/`; `scripts/bench-report.swift` summarizes and compares runs for the CHANGELOG. First results pending
- Compatibility report issue form (#5), linked from the READMEs and CONTRIBUTING
- The model's reply is streamed: the status bar shows what the model writes as it arrives, instead of only "thinking". Reasoning is not shown, and none of it goes to the log file. Retries for busy services, the https check and the redirect guard work as before; providers without streaming get plain requests automatically, and `DEEPDIVE_STREAM=0` turns it off. Actions still start once the whole reply has arrived (#28)
- Stopping (⌃⌥Esc or Stop) takes effect in the middle of an action: it cancels a model request or reply in flight and a retry's pause, long typing (also between lines), scrolling, opening an app and the waits for apps and pages. A stopped typing action never presses its Return. Every key and mouse press is released. The window shows how long the stop took (#16)
- Smarter context compaction for long tasks (#17):
  - Before a request would pass 75% of the context budget (`DEEPDIVE_CONTEXT_TOKENS`, default 64000), older steps are replaced by one "Progress so far" message built from the model's own short progress notes and a list of earlier actions. The system prompt, every task, the latest screen and screenshot and the last few steps stay as they were, and tool calls always stay paired with their results. No extra model call
  - The model is asked to start each reply in a multi-step task with one line "Progress: done …; next …"
  - With vision on, only the most recent screenshot is kept (while click_point can still use it); older ones become a placeholder
  - Token use is read from the API's `usage` when present and estimated otherwise; the log file records the tokens of each request, each task's total and every compaction (numbers only)
  - Replaces the old reset after 150 messages; a reset remains as a safety net at 400

## 0.1.0 (2026-12-21)

Real-time voice.

- Hold the right Option key in any app to say a task; release to run it. A floating panel shows what was heard. The 🎙 button in the window works the same way
- Speech is recognized on-device only (Apple Speech); recording is refused if no on-device model exists for the language
- Interrupt a running task by speaking or typing: DeepDive stops and continues with the new instruction in the same conversation
- Short spoken feedback for spoken tasks, using fixed phrases only
- New settings: `DEEPDIVE_VOICE`, `DEEPDIVE_VOICE_LANG`, `DEEPDIVE_TALK_KEY`, `DEEPDIVE_SPEAK`; new diagnostic `deepdive --voice`
- The system prompt tells the model that tasks may contain speech-recognition errors
- App icon, drawn by `scripts/make-icon.swift`
- Security hardening after an audit:
  - The log file leaves out text typed for you (only its length), the model's reasoning, questions and summaries, and raw API replies; everything it keeps is redacted
  - The API key is sent only over https (or http to this Mac), whichever source configured the address, and redirects to another server are not followed; requests keep no cookies or cache
  - Opening a site the user did not name in a task now asks first, the site already open included; a site approved once goes ahead again only without a query or fragment
  - Opening files in Finder (double-click, the Open menu item, ⌘O / ⌘↓) and launcher shortcuts (any modifier plus Space) now ask first
  - Typing, its line breaks and the final Return stop if another app comes to the front mid-way
  - Ad-hoc builds use the hardened runtime too
- A busy or briefly unavailable model service (429, 5xx, 529 such as "worker overloaded") or a dropped connection is retried up to three times (about 10 seconds in all, honouring a short Retry-After); each retry is shown in the conversation, and a final failure is explained in plain language
- README illustrations in English and Chinese (how it works, the app at a glance), drawn from the UI snapshots by `scripts/make-readme-images.swift`
- Local models: LM Studio and Ollama presets in the settings panel (no key needed, the model list is read from the server). Tested setups are listed in the README (#6)
- Model & API settings in the app (⌘,), opened automatically on first start: provider presets, a link to create a key, connection test with plain-language errors, model list. The key is stored in the Keychain; the config file and environment variables still work
- After each round of actions, DeepDive waits until the app's interface stops changing (watched with `AXObserver`) instead of sleeping a fixed time; opening pages and apps waits the same way, with a cap. The wait time is written to the log (#10)
- Opt-in voice confirmation for risky actions in spoken tasks (`DEEPDIVE_VOICE_CONFIRM=1`): a fixed spoken prompt, then up to five seconds of listening; only a clear "确认" / "yes" approves, and the dialog is always shown (#11)
- Shortcuts follow the active keyboard layout (AZERTY, QWERTZ, Dvorak, "Dvorak – QWERTY ⌘", non-Latin layouts and more): `press_keys` reads the layout with `UCKeyTranslate` on every press, so ⌘Z presses the key that types Z rather than the US position. Command shortcuts use the layout's Command layer; a key that would type a different letter or digit is never used as a stand-in, and the US map is used only when no layout can be read (#14)
- Redesigned app:
  - A floating status bar, visible in any app, shows listening (with a level meter and the live transcript), thinking, the current step, waiting for confirmation, done and errors
  - A setup checklist with one-click fixes for each permission and the on-device speech model
  - A recognition language picker
  - A conversation view with task bubbles, step lines and result cards, an empty state with examples, and a microphone button with a level ring
  - A menu bar icon; closing the window keeps DeepDive running
  - A short tap of the talk key explains that it needs to be held
- Screenshot tools are only offered to the model when Screen Recording is allowed
- Default blocklist additions (#4): Tabby, Ledger Live, Docker Desktop, iPhone Mirroring, Find My, Migration Assistant; name fallbacks for KeePassXC, LastPass, Dashlane, Enpass, Proton Pass, Authy and Ledger Live; Firebase, Mistral, OpenRouter, Google AI Studio and Hugging Face key pages; Google, Microsoft, Proton and iCloud Find account pages; 1Password (all team vaults), Bitwarden EU, LastPass, Dashlane and Proton Pass web vaults; GitLab, npm and PyPI token pages
- `meta+…` and `super+…` (which the key tool treats as Command) now count for the Cmd+Delete, launcher and Finder-open confirmations, as Cmd does
- The config file accepts `export` followed by more than one space or a tab; config parsing is now `Config.parse(_:)` and covered by tests
- More unit tests for key combos, thinking tags, risky labels, secret detection and config parsing (#3)
- Release builds: pushing a version tag builds DeepDive.app for Apple silicon and Intel (ad-hoc signed, not notarized) and attaches a zip with its SHA-256 to a draft GitHub release; `DEEPDIVE_UNIVERSAL=1 ./scripts/build-app.sh` builds the same locally (#20)
- CI actions are pinned to a commit
- The snapshot now has a compact menu bar line (top-level menus with ids; a menu opened from it is listed in full) and a line with the app's other windows; the new `focus_window` tool brings one to the front so the next snapshot reads it. Windows of a browser showing a blocked site are listed without title or id. Floating panels and dialogs of the same app are read next to the focused window (#13)
- Better Chromium and Electron coverage: `AXEnhancedUserInterface` is turned on for known Chromium browsers and Electron apps while a task runs (and off again afterwards), and the window is read again once if the first reading comes back nearly empty. Inside web pages only what is in the page's viewport is listed, scroll bars are skipped, and a snapshot that runs out of time or nodes says so (#15)

## 0.0.1 (2026-12-18)

First public preview.

- Native macOS app that completes tasks typed in plain language by reading the frontmost window through the Accessibility API and acting through tool calls
- Works with DeepSeek's official API and any OpenAI-compatible endpoint
- Actions: click, type (including Chinese), shortcuts, open apps and URLs, scroll, wait, ask the user
- Optional screenshots of the frontmost window for vision-capable models
- Safety: blocklist for sensitive apps (including script runners, system security prompts and remote-desktop tools) and sites, credential redaction, confirmation for risky actions, single-window screenshots, re-checking the app and page before every action, a prompt rule that treats on-screen text as untrusted data, and a global stop hotkey (⌃⌥Esc)
- Terminal diagnostics: `--check`, `--models`, `--policy`, `--version`
