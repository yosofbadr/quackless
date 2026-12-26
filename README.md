<img src="raycast/assets/icon.png" width="96" alt="Quackless logo">

# Quackless

macOS turns your music and videos down when you join a call. Quackless keeps them at full volume. Hear the difference on the [Quackless website](https://quackless.yosofbadr.com).

![Quackless in Raycast](raycast/media/quackless.png)

## How to use it

Quackless sits in your menu bar and starts by itself when an app uses your microphone. Pick a setting from its menu:

- **During Calls** protects your sound while you're on a call.
- **Always** covers the first few seconds of a call too.
- **Lock to Mac Microphone** stops Bluetooth headphones switching to muffled call sound.
- **Mute Calls While Dictating** silences other apps' microphone input while you dictate (uses the optional virtual mic driver; install with `just install-driver`).

There is also a [Raycast extension](raycast), a `quackless` command and a [skill for coding agents](skills/quackless). Run `quackless help` to see what the command can do.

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

- Nothing is recorded or sent anywhere. macOS asks for the recording permission because Quackless plays your apps' sound back itself.
- Sound from the call app isn't protected. For a call in your browser, that can include other tabs.
- If you share your whole screen, people may hear your sound twice. Share a window instead.
- Other apps that change volume per app can clash with it, so quit them first.
- Apple doesn't officially support this, so a macOS update could break it.

## Develop

You need [just](https://just.systems). Run `just setup` once. `just dev` builds the app, installs it and opens it, and `just check` runs every check.

[How it works](docs/how-it-works.md)
