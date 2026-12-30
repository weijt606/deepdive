# Privacy

DeepDive has no servers and collects no telemetry. This document explains where your data goes when you use it.

## What leaves your Mac

On every step of a task, DeepDive sends the following to **the model provider you configured** (the address in the app settings or `DEEPDIVE_BASE_URL`):

- The task you typed or said (as text; audio never leaves your Mac)
- A text description of the frontmost window: button labels, text fields and their contents, visible text, and the page URL in browsers
- A screenshot of the frontmost window (never the whole screen), **only** if `DEEPDIVE_VISION=1` and the model asks for one
- The names of your other running apps

Before sending, DeepDive:

- Asks before it reads an app for the first time (per-app consent, on by default): until you click **Allow for 8 Hours** or **Always Allow**, nothing from that app is read or sent
- Withholds everything from blocked apps and sites (see `deepdive --policy`)
- Replaces strings that look like credentials (API keys, tokens, private keys, `password=` values) with `[REDACTED]`
- Never reads the contents of password fields
- Captures only the frontmost window in screenshots, after checking that its app and page are allowed

Redaction is pattern-based and **cannot catch everything**. Assume that anything visible in the frontmost window may be sent.

## Voice

- Speech is recognized by Apple's **on-device** speech recognizer. DeepDive sets `requiresOnDeviceRecognition`, so if your Mac has no on-device model for the language, it refuses to record rather than fall back to Apple's servers.
- On macOS 26 and later, DeepDive can download a missing speech model after you click **Download**. macOS fetches it from Apple. Speech in such a language is recognized with Apple's `SpeechAnalyzer`, which runs on this Mac only; no recording is sent for it either.
- The microphone is only on while you hold the talk key (it turns on once the key has been down for 0.15 seconds, so a tap never records; pressing another key with it cancels), or after you click 🎙 until you click again, and never longer than one minute per recording. A floating panel shows that DeepDive is listening. Pressing another key, clicking or scrolling while holding the talk key cancels the recording.
- Recordings are never saved or sent anywhere. Only the recognized text is used, exactly like a typed task: it is sent to your model provider and written to the local log (with secrets redacted).
- Voice confirmation (`DEEPDIVE_VOICE_CONFIRM=1`, off by default): when a spoken task needs confirmation, DeepDive asks on the screen and listens for at most eight seconds (with `DEEPDIVE_SPEAK` on, for at most five seconds after a fixed spoken prompt), shown in the status bar. Only a clear "确认" / "yes" approves; the confirmation dialog is shown either way. The microphone cannot tell your voice from other sound, so do not turn this on while audio is playing.
- DeepDive replies in text at the top of the screen, visible to anyone who can see or record your screen. Spoken feedback is off by default; it uses fixed phrases ("Done", "Please confirm") and never reads screen content aloud.

## Your model provider

What happens to that data is governed by your provider's terms and privacy policy, not by DeepDive.
For example, DeepSeek's official API is operated from mainland China, and other providers process data in other jurisdictions.
With a local model (LM Studio, Ollama on `localhost`) nothing leaves your Mac, but make sure the model server is running: see "Known limits" in [SECURITY.md](SECURITY.md).
If you handle personal data, customer data, or confidential work material, check that sending it to your provider is allowed by your organization and by applicable law (such as GDPR or China's PIPL).

## What stays on your Mac

- macOS Keychain: the API key you save in the app's settings (item "DeepDive API key"). It is sent only to the address you configured, which must be https (or http to this Mac); redirects to another server are not followed
- App preferences: the model address, model name and screenshot switch you saved in the app
- `~/.config/deepdive/config`, if you use it: your API key and settings (keep it at `chmod 600`)
- App preferences: the apps you allowed with **Always Allow** (bundle id, name and date). Review and remove them in **Privacy & Safety**. They are a convenience, not a barrier: any program running as your user can change app preferences, and an approval is tied to the bundle id only
- `~/Library/Application Support/DeepDive/history.json` (readable only by you), unless you turn task history off: for each task, the task text with secrets redacted, how it ended (done, failed, stopped, out of steps, interrupted), when it started, how long it took, the number of steps and whether you spoke it. Screen content, the model's answers and summaries, and text typed for you are never stored in it. At most 200 tasks are kept. Clear it with **Clear History** in the task history or in **Privacy & Safety**, or delete the file
- `~/Library/Application Support/DeepDive/skills/*.json` (readable only by you), only for tasks you save with **Save as Skill…**: the name and the task text (secrets redacted), and for each step the action, the app's bundle id, the site's host in browsers, the role and label of the control, the shortcut, and app names or plain web addresses that were opened. Text typed for you is replaced by the parameter you name; if you leave a text in the task field of the dialog, it is stored. Window contents, links, list rows and page tabs are not stored. You see the steps before saving. Delete a skill under **Skills…**, or delete the file. What you fill in when you run a skill is not stored; if the model takes over, the task, those values and the skill's steps are sent to your model provider
- `~/Library/Logs/DeepDive/deepdive.log` (readable only by you): your tasks and the actions taken, including the labels of what was clicked, with secrets redacted. Text typed for you is recorded only as its length. The model's reasoning, questions and summaries, raw API replies and screen snapshots are never written to it. Delete it at any time.

## Using DeepDive responsibly

Only use DeepDive on devices and accounts you are authorized to control. Automated interaction may be against the terms of some websites and services; you are responsible for complying with them.
