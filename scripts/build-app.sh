#!/bin/bash
# Builds build/Quackless.app. Set SIGN_IDENTITY to sign with a certificate (default: ad hoc).
# SWIFT_FLAGS adds options to swift build.
set -euo pipefail
cd "$(dirname "$0")/.."
read -ra flags <<<"-c release ${SWIFT_FLAGS:-}"
"$PWD/scripts/build-driver.sh"
swift build "${flags[@]}"
app=build/Quackless.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
bin="$(swift build "${flags[@]}" --show-bin-path)"
cp "$bin/Quackless" "$app/Contents/MacOS/"
cp "$bin/quackless-cli" "$app/Contents/Helpers/quackless"
cp Info.plist "$app/Contents/"
cp AppIcon.icns "$app/Contents/Resources/"
cp -R build/QuacklessMic.driver "$app/Contents/Resources/"
codesign --force --options runtime --identifier io.github.yosofbadr.quackless.cli --sign "${SIGN_IDENTITY:--}" "$app/Contents/Helpers/quackless"
codesign --force --options runtime --entitlements Entitlements.plist --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
echo "Built $PWD/$app"
