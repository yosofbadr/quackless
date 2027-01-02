<img src="raycast/assets/icon.png" width="96" alt="Quackless logo">

# Quackless

macOS turns your music and videos down when you join a call, and gives you no per-app volume control. Quackless keeps your audio at full volume, lets you control volume and boost per app, and mutes calls while you dictate. Hear the difference on the [Quackless website](https://quackless.yosofbadr.com).

![Quackless in Raycast](raycast/media/quackless.png)

## How to use it

Quackless sits in your menu bar with a popover for live audio control:

- **Per-app volume, mute and boost (up to 400%)** for apps playing audio, plus output and input device switching.
- **During Calls / Always** keeps other apps at full volume during calls instead of letting macOS duck them.
- **Lock to Mac Microphone** stops Bluetooth headphones switching to muffled call sound.
- **Mute Calls While Dictating** silences other apps' microphone input while you dictate (uses the optional virtual mic driver; install with `just install-driver`).

There is also a [Raycast extension](raycast), a `quackless` command (`quackless help`) and a [skill for coding agents](skills/quackless) (`npx skills add yosofbadr/quackless`).

## Install

You need macOS 14.2 or later and [Homebrew](https://brew.sh).

```sh
brew install yosofbadr/tap/quackless
quackless on
```

Allow audio recording when macOS asks. To open Quackless at login, run `quackless login-on`.

After an update, quit Quackless from its menu and run `quackless on` again. macOS may ask for permission again too.

To remove it, run `quackless login-off`, quit it from its menu, then run `brew uninstall quackless`.

To build it without Homebrew, clone this repo and run `./scripts/install.sh`.

## Good to know

- Nothing is recorded or sent anywhere by default. macOS asks for the recording permission because Quackless plays your apps' sound back itself. Optional anonymous usage and error stats (never audio, app names, or device names) stay off unless you enable them in the menu, and **Send Feedback…** only sends what you review and submit.
- Sound from the call app isn't protected. For a call in your browser, that can include other tabs.
- If you share your whole screen, people may hear your sound twice. Share a window instead.
- Other apps that change volume per app can clash with it, so quit them first.
- Apple doesn't officially support this, so a macOS update could break it.

## Develop

You need [just](https://just.systems). Run `just setup` once. `just dev` builds the app, installs it and opens it, and `just check` runs every check.

[How it works](docs/how-it-works.md) · More tools by [Yosof Badr](https://yosofbadr.com).
