---
name: quackless
description: Control Quackless, the macOS menu bar audio manager for call anti-ducking, per-app volume/mute/boost, and dictation call-muting, with its `quackless` CLI. Use when the user asks to check or change call volume protection, per-app volume, the Mac microphone lock, or dictation muting.
---

Run `quackless help` for the commands and exit codes. The text comes from the installed version, so it matches what that version can do.

- Add `--json` to every command and read the resulting state from the one JSON object it prints.
- Exit code 4 means macOS is blocking the request, and only the user can lift that. Ask them to allow Quackless in System Settings > Privacy & Security > Screen & System Audio Recording, then run the command again.
- When `quackless` is not found, the app is not installed. Offer `brew install yosofbadr/tap/quackless`.
