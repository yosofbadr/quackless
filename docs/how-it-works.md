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

## Per-app volume, mute and boost

Apps at their default 100% play straight to macOS with zero overhead. When you adjust an app's slider or mute it (in the menu bar popover, Raycast, or `quackless volume <bundle-id> <0-400|reset>`):

1. Quackless creates a private `CATapDescription` for that app's process group (grouping multi-process apps such as browser helpers under one slider) and replays it through a smooth gain ramp.
2. Volumes above 100% (up to 400%) apply soft clipping above 0.9 to avoid harsh digital distortion.
3. Any app handled by the per-app mixer is excluded from the bulk anti-ducking tap so it is never played twice, while still benefiting from Quackless's call anti-ducking exemption.

## Mute calls while dictating

macOS allows multiple apps to read the same microphone at once, so dictating while on a call normally broadcasts your dictation to everyone on the call.

When **Mute Calls While Dictating** is enabled (and `QuacklessMic.driver` is installed in `/Library/Audio/Plug-Ins/HAL/`):

1. Quackless sets **Quackless Microphone** (mono, 48 kHz) as macOS Default Input so call apps read from it. Keep your dictation app (such as Superwhisper) set to your physical Mac microphone.
2. When a call app opens Quackless Microphone, Quackless bridges your physical microphone into the driver's hidden feed device with no hardware resampling at 48 kHz. Outside calls, the bridge stays off so your microphone stays idle.
3. Quackless watches CoreAudio's `kAudioProcessPropertyIsRunningInput` for dictation apps (built-in support for Superwhisper, Wispr Flow, MacWhisper, VoiceInk, Spokenly, Aqua Voice, Willow Voice, Monologue, Whispering, Handy, and macOS Dictation; add any other app from the popover's **Add App…** button or `quackless dictation-app add <bundle-id>`). While a dictation app is recording, `QuacklessMic.driver` fades `ReadInput` directly to silence over 10 ms and holds for 150 ms after release, so even `VoiceProcessingIO` apps (WhatsApp, FaceTime, Zoom, Meet) are muted cleanly.
4. If a dictation app is set to Quackless Microphone (or an active call app bypasses Quackless Microphone), Quackless warns you immediately so neither breaks silently.
5. Disabling the setting or quitting Quackless restores your physical microphone as macOS Default Input.

## Lock to Mac Microphone

When **Lock to Mac Microphone** is enabled, Quackless keeps macOS Default Input (and the physical source behind Quackless Microphone) off Bluetooth headsets so macOS does not drop them into mono HFP/SCO call quality. It also watches the default Bluetooth output's nominal sample rate and restores it to its highest stereo rate (44.1 or 48 kHz) if an app's call teardown (such as `VoiceProcessingIO`) leaves the headset stuck at 16 kHz HFP while its Bluetooth microphone is idle.
