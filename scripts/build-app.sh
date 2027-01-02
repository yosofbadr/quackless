#!/bin/bash
# Builds build/Quackless.app.
# Set APPLE_SIGN_IDENTITY (or SIGN_IDENTITY) to sign with a certificate (default: ad hoc "-").
# Set QUACKLESS_DISABLE_SPARKLE=1 to build without Sparkle (offline Homebrew Formula builds).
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

if [ "${QUACKLESS_DISABLE_SPARKLE:-0}" != "1" ]; then
  sparkle_src=""
  if [ -d "$bin/Sparkle.framework" ]; then
    sparkle_src="$bin/Sparkle.framework"
  elif [ -d ".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" ]; then
    sparkle_src=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
  fi
  if [ -n "$sparkle_src" ]; then
    mkdir -p "$app/Contents/Frameworks"
    ditto "$sparkle_src" "$app/Contents/Frameworks/Sparkle.framework"
    if ! otool -l "$app/Contents/MacOS/Quackless" | grep -q '@executable_path/../Frameworks'; then
      install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/Quackless"
    fi
  fi
fi

sparkle_fw="$app/Contents/Frameworks/Sparkle.framework"
if [ "$sign_identity" != "-" ]; then
  codesign_args=(--force --options runtime --timestamp)
  if [ -n "${APPLE_KEYCHAIN_PATH:-}" ]; then
    codesign_args+=(--keychain "$APPLE_KEYCHAIN_PATH")
  fi
  if [ -d "$sparkle_fw" ]; then
    sparkle_ver="$sparkle_fw/Versions/B"
    [ -d "$sparkle_ver" ] || sparkle_ver="$sparkle_fw/Versions/Current"
    codesign "${codesign_args[@]}" --sign "$sign_identity" "$sparkle_ver/XPCServices/Installer.xpc"
    codesign "${codesign_args[@]}" --sign "$sign_identity" "$sparkle_ver/XPCServices/Downloader.xpc"
    codesign "${codesign_args[@]}" --sign "$sign_identity" "$sparkle_ver/Updater.app"
    codesign "${codesign_args[@]}" --sign "$sign_identity" "$sparkle_ver/Autoupdate"
    codesign "${codesign_args[@]}" --sign "$sign_identity" "$sparkle_fw"
  fi
  codesign "${codesign_args[@]}" --identifier io.github.yosofbadr.quackless.cli --sign "$sign_identity" "$app/Contents/Helpers/quackless"
  codesign "${codesign_args[@]}" --entitlements Entitlements.plist --sign "$sign_identity" "$app"
  codesign --verify --deep --strict --verbose=2 "$app/Contents/Helpers/quackless"
  codesign --verify --deep --strict --verbose=2 "$app"
else
  if [ -d "$sparkle_fw" ]; then
    sparkle_ver="$sparkle_fw/Versions/B"
    [ -d "$sparkle_ver" ] || sparkle_ver="$sparkle_fw/Versions/Current"
    codesign --force --options runtime --sign - "$sparkle_ver/XPCServices/Installer.xpc"
    codesign --force --options runtime --sign - "$sparkle_ver/XPCServices/Downloader.xpc"
    codesign --force --options runtime --sign - "$sparkle_ver/Updater.app"
    codesign --force --options runtime --sign - "$sparkle_ver/Autoupdate"
    codesign --force --options runtime --sign - "$sparkle_fw"
  fi
  codesign --force --options runtime --identifier io.github.yosofbadr.quackless.cli --sign - "$app/Contents/Helpers/quackless"
  codesign --force --options runtime --entitlements Entitlements.plist --sign - "$app"
  codesign --verify --strict --deep "$app"
fi
echo "Built $PWD/$app"
