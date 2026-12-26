#!/bin/bash
# Builds build/QuacklessMic.driver (a CoreAudio AudioServerPlugIn virtual microphone).
# Set SIGN_IDENTITY to sign with a certificate (default: ad hoc).
set -euo pipefail
cd "$(dirname "$0")/.."
driver=build/QuacklessMic.driver
rm -rf "$driver"
mkdir -p "$driver/Contents/MacOS"
clang -bundle -O2 -Wall -Wextra -Werror \
  -mmacosx-version-min=14.2 \
  -framework CoreAudio -framework CoreFoundation \
  -o "$driver/Contents/MacOS/QuacklessMic" \
  Driver/QuacklessMic.c
cp Driver/Info.plist "$driver/Contents/"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$driver"
codesign --verify --strict "$driver"
echo "Built $PWD/$driver"
