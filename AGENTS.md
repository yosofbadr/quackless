# Quackless

This repo holds the app and every client that talks to it: the `quackless` command, the Raycast extension in `raycast/` and the agent skill in `skills/quackless`.

## The protocol

The app answers one JSON line per request on a Unix socket. `Request` and `Status` in `Sources/QuacklessCore/Control.swift` are the definition. `raycast/src/agent.ts` repeats both by hand, so change it in the same commit as `Control.swift`.

## Commands

Run `just` to list the recipes. Run `just check` before every commit.
