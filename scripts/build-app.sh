#!/bin/bash
# Builds build/Quackless.app.
# Set APPLE_SIGN_IDENTITY (or SIGN_IDENTITY) to sign with a certificate (default: ad hoc "-").
# SWIFT_FLAGS adds options to swift build.
set -euo pipefail
cd "$(dirname "$0")/.."
sign_identity="${APPLE_SIGN_IDENTITY:-${SIGN_IDENTITY:--}}"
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
ditto build/QuacklessMic.driver "$app/Contents/Resources/QuacklessMic.driver"
if [ "$sign_identity" != "-" ]; then
  codesign_args=(--force --options runtime --timestamp)
  if [ -n "${APPLE_KEYCHAIN_PATH:-}" ]; then
    codesign_args+=(--keychain "$APPLE_KEYCHAIN_PATH")
  fi
  codesign "${codesign_args[@]}" --identifier io.github.yosofbadr.quackless.cli --sign "$sign_identity" "$app/Contents/Helpers/quackless"
  codesign "${codesign_args[@]}" --entitlements Entitlements.plist --sign "$sign_identity" "$app"
  codesign --verify --deep --strict --verbose=2 "$app/Contents/Helpers/quackless"
  codesign --verify --deep --strict --verbose=2 "$app"
else
  codesign --force --options runtime --identifier io.github.yosofbadr.quackless.cli --sign - "$app/Contents/Helpers/quackless"
  codesign --force --options runtime --entitlements Entitlements.plist --sign - "$app"
  codesign --verify --strict --deep "$app"
fi
echo "Built $PWD/$app"
