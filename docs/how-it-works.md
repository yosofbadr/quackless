# How it works

When a call starts, macOS lowers every other app on the same output. It never lowers an app that is itself asking for others to be lowered. Quackless uses that rule:

1. It notices that an app is using a microphone.
2. It captures and mutes every app except the call app, then plays their sound back itself.
3. It asks macOS to lower other audio to 99.9%, which you can't hear. macOS then leaves the sound Quackless plays at full volume.

The call app is left alone, so its echo cancellation keeps working. If Quackless quits or crashes, your other apps play directly again.

The request in step 3 uses `AudioDeviceDuck`, a macOS function that Apple doesn't document.

## The menu bar icon

- **Solid ear cups:** protecting your sound.
- **Outlined ear cups:** waiting for a call.
- **Crossed out:** off.
- **Warning triangle:** something needs fixing. Open the menu to see what.

If you hide the icon, open Quackless again to bring it back.

## Limits

- Other apps play slightly late while protection is on.
- With **During Calls**, the start of a call can be quiet for a few seconds on a busy Mac.

## The command

`quackless` only sends requests to the app, so your terminal needs no audio permission. Add `--json` to any command to get the state as one JSON object.
