#!/bin/bash
# Builds release archives in dist/:
#   - quackless-<ver>-src.tar.gz (source tarball for Homebrew)
#   - Quackless-<ver>-macos.zip (Quackless.app, quackless CLI, QuacklessMic.driver)
#   - Quackless-<ver>.dmg (drag-to-Applications installer)
#   - appcast.xml (when SPARKLE_PRIVATE_KEY and sign_update are available)
#   - SHA256SUMS
# Set APPLE_SIGN_IDENTITY to sign with a Developer ID certificate (default: ad hoc "-").
# Set APPLE_NOTARY_KEY_PATH, APPLE_NOTARY_KEY_ID, and APPLE_NOTARY_ISSUER_ID to notarize and staple.
# Set SPARKLE_PRIVATE_KEY and SPARKLE_SIGN_UPDATE (or sign_update on PATH) to generate appcast.xml.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-${VERSION:-$(plutil -extract CFBundleShortVersionString raw Info.plist)}}"
version="${version#v}"
source_ref="${SOURCE_REF:-HEAD}"
sign_identity="${APPLE_SIGN_IDENTITY:-${SIGN_IDENTITY:--}}"

mkdir -p dist
src_tar="dist/quackless-${version}-src.tar.gz"
macos_zip="dist/Quackless-${version}-macos.zip"
dmg_path="dist/Quackless-${version}.dmg"
appcast_xml="dist/appcast.xml"
rm -f "$src_tar" "$macos_zip" "$dmg_path" "$appcast_xml" dist/SHA256SUMS

git archive --format=tar.gz --prefix="quackless-${version}/" "$source_ref" -o "$src_tar"

"$PWD/scripts/build-app.sh"

stage="$(mktemp -d)"
dmg_stage="$(mktemp -d)"
trap 'rm -rf "$stage" "$dmg_stage"' EXIT

ditto build/Quackless.app "$stage/Quackless.app"
ditto build/Quackless.app/Contents/Helpers/quackless "$stage/quackless"
ditto build/QuacklessMic.driver "$stage/QuacklessMic.driver"

ditto -c -k --norsrc "$stage" "$macos_zip"

notary_key_path="${APPLE_NOTARY_KEY_PATH:-}"
notary_key_id="${APPLE_NOTARY_KEY_ID:-}"
notary_issuer_id="${APPLE_NOTARY_ISSUER_ID:-}"
notarize=0

notarize_artifact() {
  local artifact="$1"
  local notary_output notary_status submission_id
  notary_output="$(xcrun notarytool submit "$artifact" \
    --key "$notary_key_path" \
    --key-id "$notary_key_id" \
    --issuer "$notary_issuer_id" \
    --wait \
    --output-format json)"
  printf '%s\n' "$notary_output"
  notary_status="$(/usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' <<<"$notary_output")"
  if [ "$notary_status" != "Accepted" ]; then
    submission_id="$(/usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' <<<"$notary_output")"
    if [ -n "$submission_id" ]; then
      xcrun notarytool log "$submission_id" \
        --key "$notary_key_path" \
        --key-id "$notary_key_id" \
        --issuer "$notary_issuer_id" >&2 || true
    fi
    echo "Notarization failed for $artifact with status: ${notary_status:-unknown}" >&2
    exit 1
  fi
}

if [ "$sign_identity" != "-" ]; then
  if [ -n "$notary_key_path" ] || [ -n "$notary_key_id" ] || [ -n "$notary_issuer_id" ]; then
    if [ -z "$notary_key_path" ] || [ -z "$notary_key_id" ] || [ -z "$notary_issuer_id" ]; then
      echo "Partial notarization config: set APPLE_NOTARY_KEY_PATH, APPLE_NOTARY_KEY_ID, and APPLE_NOTARY_ISSUER_ID together" >&2
      exit 1
    fi
    if [ ! -f "$notary_key_path" ]; then
      echo "Notary key file not found: $notary_key_path" >&2
      exit 1
    fi
    notarize=1
  else
    echo "Skipping notarization (APPLE_NOTARY_* not set)"
  fi
fi

if [ "$notarize" -eq 1 ]; then
  notarize_artifact "$macos_zip"
  xcrun stapler staple "$stage/Quackless.app"
  xcrun stapler validate "$stage/Quackless.app"
  rm -f "$macos_zip"
  ditto -c -k --norsrc "$stage" "$macos_zip"
fi

ditto "$stage/Quackless.app" "$dmg_stage/Quackless.app"
ln -s /Applications "$dmg_stage/Applications"
hdiutil create -volname "Quackless" -srcfolder "$dmg_stage" -ov -format UDZO "$dmg_path"

if [ "$sign_identity" != "-" ]; then
  dmg_codesign_args=(--force --timestamp)
  if [ -n "${APPLE_KEYCHAIN_PATH:-}" ]; then
    dmg_codesign_args+=(--keychain "$APPLE_KEYCHAIN_PATH")
  fi
  codesign "${dmg_codesign_args[@]}" --sign "$sign_identity" "$dmg_path"
  codesign --verify --verbose=2 "$dmg_path"

  if [ "$notarize" -eq 1 ]; then
    notarize_artifact "$dmg_path"
    xcrun stapler staple "$dmg_path"
    xcrun stapler validate "$dmg_path"
  fi
fi

sign_update_bin="${SPARKLE_SIGN_UPDATE:-$(command -v sign_update || true)}"
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ] && [ -n "$sign_update_bin" ] && [ -x "$sign_update_bin" ]; then
  ed_signature="$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$sign_update_bin" -p --ed-key-file - "$macos_zip")"
  if [ -z "$ed_signature" ]; then
    echo "Failed to generate Sparkle EdDSA signature for $macos_zip" >&2
    exit 1
  fi
  build_version="$(plutil -extract CFBundleVersion raw Info.plist)"
  zip_length="$(stat -f%z "$macos_zip")"
  pub_date="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
  download_url="https://github.com/yosofbadr/quackless/releases/download/v${version}/Quackless-${version}-macos.zip"
  cat > "$appcast_xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Quackless</title>
    <link>https://github.com/yosofbadr/quackless</link>
    <description>Quackless updates</description>
    <language>en</language>
    <item>
      <title>Version ${version}</title>
      <pubDate>${pub_date}</pubDate>
      <sparkle:version>${build_version}</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.2</sparkle:minimumSystemVersion>
      <enclosure url="${download_url}" length="${zip_length}" type="application/octet-stream" sparkle:edSignature="${ed_signature}" />
    </item>
  </channel>
</rss>
EOF
elif [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
  echo "Skipping appcast.xml (SPARKLE_SIGN_UPDATE / sign_update not found)" >&2
fi

(
  cd dist
  rm -f SHA256SUMS
  shasum -a 256 * > "$stage/SHA256SUMS"
  mv "$stage/SHA256SUMS" SHA256SUMS
)

echo "Built release artifacts in $PWD/dist:"
ls -la dist
