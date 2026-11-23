<img src="raycast/assets/icon.png" width="96" alt="Quackless logo">

# Quackless

macOS turns your music and videos down when you join a call. Quackless keeps them at full volume.

![Quackless in Raycast](raycast/media/quackless.png)

## How to use it

Quackless sits in your menu bar and starts by itself when an app uses your microphone. Pick a setting from its menu:

- **During Calls** protects your sound while you're on a call.
- **Always** covers the first few seconds of a call too.
- **Lock to Mac Microphone** stops Bluetooth headphones switching to muffled call sound.

There is also a [Raycast extension](raycast) and a `quackless` command. Run `quackless help` to see what it can do.

## Install

You need macOS 14.2 or later and Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/yosofbadr/quackless.git
cd quackless
./scripts/install.sh
```

Choose **During Calls** in the menu, then allow audio recording when macOS asks. To remove it, run `./scripts/uninstall.sh`.

## Good to know

- Nothing is recorded or sent anywhere. macOS asks for the recording permission because Quackless plays your apps' sound back itself.
- Sound from the call app isn't protected. For a call in your browser, that can include other tabs.
- If you share your whole screen, people may hear your sound twice. Share a window instead.
- Other apps that change volume per app can clash with it, so quit them first.
- Apple doesn't officially support this, so a macOS update could break it.

[How it works](docs/how-it-works.md)
