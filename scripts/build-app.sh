#!/bin/bash
# Builds build/Quackless.app. Set SIGN_IDENTITY to sign with a certificate (default: ad hoc).
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app=build/Quackless.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
bin="$(swift build -c release --show-bin-path)"
cp "$bin/Quackless" "$app/Contents/MacOS/"
cp "$bin/quackless-cli" "$app/Contents/Helpers/quackless"
cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
codesign --force --options runtime --identifier io.github.yosofbadr.quackless.cli --sign "${SIGN_IDENTITY:--}" "$app/Contents/Helpers/quackless"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
echo "Built $PWD/$app"
