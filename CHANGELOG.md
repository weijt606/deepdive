# Changelog

## 0.0.1 (unreleased)

First public preview.

- Native macOS app that completes tasks typed in plain language by reading the frontmost window through the Accessibility API and acting through tool calls
- Works with DeepSeek's official API and any OpenAI-compatible endpoint
- Actions: click, type (including Chinese), shortcuts, open apps and URLs, scroll, wait, ask the user
- Optional screenshots of the frontmost window for vision-capable models
- Safety: blocklist for sensitive apps (including script runners, system security prompts and remote-desktop tools) and sites, credential redaction, confirmation for risky actions, single-window screenshots, re-checking the app and page before every action, a prompt rule that treats on-screen text as untrusted data, and a global stop hotkey (⌃⌥Esc)
- Terminal diagnostics: `--check`, `--models`, `--policy`, `--version`
