# Privacy

DeepDive has no servers and collects no telemetry. This document explains where your data goes when you use it.

## What leaves your Mac

On every step of a task, DeepDive sends the following to **the model provider you configured** (`DEEPDIVE_BASE_URL`):

- The task you typed
- A text description of the frontmost window: button labels, text fields and their contents, visible text, and the page URL in browsers
- A screenshot of the frontmost window (never the whole screen), **only** if `DEEPDIVE_VISION=1` and the model asks for one
- The names of your other running apps

Before sending, DeepDive:

- Withholds everything from blocked apps and sites (see `deepdive --policy`)
- Replaces strings that look like credentials (API keys, tokens, private keys, `password=` values) with `[REDACTED]`
- Never reads the contents of password fields
- Captures only the frontmost window in screenshots, after checking that its app and page are allowed

Redaction is pattern-based and **cannot catch everything**. Assume that anything visible in the frontmost window may be sent.

## Your model provider

What happens to that data is governed by your provider's terms and privacy policy, not by DeepDive.
For example, DeepSeek's official API is operated from mainland China, and other providers process data in other jurisdictions.
If you handle personal data, customer data, or confidential work material, check that sending it to your provider is allowed by your organization and by applicable law (such as GDPR or China's PIPL).

## What stays on your Mac

- `~/.config/deepdive/config`: your API key and settings (keep it at `chmod 600`)
- `~/Library/Logs/DeepDive/deepdive.log`: your tasks and the actions taken. It never contains screen snapshots. Delete it at any time.

## Using DeepDive responsibly

Only use DeepDive on devices and accounts you are authorized to control. Automated interaction may be against the terms of some websites and services; you are responsible for complying with them.
