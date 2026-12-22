# Security Policy

DeepDive controls your Mac on behalf of a language model, so security issues matter a lot to us.

## Reporting a vulnerability

Please **do not** open a public issue for security problems. Use GitHub's private reporting instead:
**Security → Report a vulnerability** on this repository.

Include what you found, how to reproduce it, and the DeepDive version (`deepdive --version`).
We aim to acknowledge reports within 7 days.

Things we especially want to hear about:

- Ways to make DeepDive read or operate a blocked app or site
- Prompt injection that makes DeepDive act without the user's confirmation on a risky action
- Secrets that reach the model provider despite redaction
- Anything that makes DeepDive's permissions usable by other processes

## Supported versions

Only the latest release receives security fixes while the project is in 0.x.

## Built-in safeguards

See the "Safety design" section of the README. They reduce risk but cannot remove it:
a model operating your computer can still make mistakes. Do not use DeepDive on machines
where a mistake would be unacceptable (production consoles, financial accounts, other people's devices).

## Known limits of the safeguards

- **Local model servers are not authenticated.** With the LM Studio or Ollama preset, DeepDive talks to whatever listens on `localhost:1234` or `localhost:11434`. If that server is not running, another program of your user account could listen there, receive the screen contents and answer with actions. The blocklist and confirmations still apply. Start your model server before DeepDive and quit DeepDive when you stop it.
- **Settings in your account are trusted.** "Always allow" decisions, the config file and the app's preferences can be changed by any program running as your user. They are conveniences, not a barrier against malware already on your Mac.
- **Skill files are trusted as much as your settings.** Any program running as your user can change `~/Library/Application Support/DeepDive/skills/`. A skill runs only when you click **Run**, its steps are shown there, and it goes through the same blocklist, consent and confirmations as the model. But the mark for "asked when recorded" is in the file, so look at the steps before you run a skill you did not save yourself.
- **Short web searches are not confirmed.** The model may open a results page on Google, Bing or Baidu without asking. A page that tricks the model could cause a search with words from your screen (at most 120 characters, never anything that looks like a credential). The search engine and your browser history would see them; the page would not.
- **Window titles and menu labels are sent as screen content.** Other windows of the app in front are listed by title (windows showing a blocked site, or not checked in time, are listed without title). History and bookmark menus are not read.
