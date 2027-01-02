#!/bin/bash
# Builds build/QuacklessMic.driver (a CoreAudio AudioServerPlugIn virtual microphone).
# Set APPLE_SIGN_IDENTITY (or SIGN_IDENTITY) to sign with a certificate (default: ad hoc "-").
set -euo pipefail
cd "$(dirname "$0")/.."
sign_identity="${APPLE_SIGN_IDENTITY:-${SIGN_IDENTITY:--}}"
driver=build/QuacklessMic.driver
rm -rf "$driver"
mkdir -p "$driver/Contents/MacOS"
clang -bundle -O2 -Wall -Wextra -Werror \
  -mmacosx-version-min=14.2 \
  -framework CoreAudio -framework CoreFoundation \
  -o "$driver/Contents/MacOS/QuacklessMic" \
  Driver/QuacklessMic.c
cp Driver/Info.plist "$driver/Contents/"
if [ "$sign_identity" != "-" ]; then
  codesign_args=(--force --options runtime --timestamp)
  if [ -n "${APPLE_KEYCHAIN_PATH:-}" ]; then
    codesign_args+=(--keychain "$APPLE_KEYCHAIN_PATH")
  fi
  codesign "${codesign_args[@]}" --sign "$sign_identity" "$driver"
  codesign --verify --deep --strict --verbose=2 "$driver"
else
  codesign --force --options runtime --sign - "$driver"
  codesign --verify --strict "$driver"
fi
echo "Built $PWD/$driver"
