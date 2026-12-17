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
