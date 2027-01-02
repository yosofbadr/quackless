#!/bin/bash
# Builds release archives in dist/:
#   - quackless-<ver>-src.tar.gz (source tarball for Homebrew)
#   - Quackless-<ver>-macos.zip (Quackless.app, quackless CLI, QuacklessMic.driver)
#   - SHA256SUMS
# Set APPLE_SIGN_IDENTITY to sign with a Developer ID certificate (default: ad hoc "-").
# Set APPLE_NOTARY_KEY_PATH, APPLE_NOTARY_KEY_ID, and APPLE_NOTARY_ISSUER_ID to notarize and staple.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-${VERSION:-$(plutil -extract CFBundleShortVersionString raw Info.plist)}}"
version="${version#v}"
source_ref="${SOURCE_REF:-HEAD}"
sign_identity="${APPLE_SIGN_IDENTITY:-${SIGN_IDENTITY:--}}"

mkdir -p dist
src_tar="dist/quackless-${version}-src.tar.gz"
macos_zip="dist/Quackless-${version}-macos.zip"
rm -f "$src_tar" "$macos_zip" dist/SHA256SUMS

git archive --format=tar.gz --prefix="quackless-${version}/" "$source_ref" -o "$src_tar"

"$PWD/scripts/build-app.sh"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

ditto build/Quackless.app "$stage/Quackless.app"
ditto build/Quackless.app/Contents/Helpers/quackless "$stage/quackless"
ditto build/QuacklessMic.driver "$stage/QuacklessMic.driver"

ditto -c -k --norsrc "$stage" "$macos_zip"

notary_key_path="${APPLE_NOTARY_KEY_PATH:-}"
notary_key_id="${APPLE_NOTARY_KEY_ID:-}"
notary_issuer_id="${APPLE_NOTARY_ISSUER_ID:-}"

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

    notary_output="$(xcrun notarytool submit "$macos_zip" \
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
      echo "Notarization failed with status: ${notary_status:-unknown}" >&2
      exit 1
    fi

    xcrun stapler staple "$stage/Quackless.app"
    xcrun stapler validate "$stage/Quackless.app"
    rm -f "$macos_zip"
    ditto -c -k --norsrc "$stage" "$macos_zip"
  else
    echo "Skipping notarization (APPLE_NOTARY_* not set)"
  fi
fi

(
  cd dist
  rm -f SHA256SUMS
  shasum -a 256 * > "$stage/SHA256SUMS"
  mv "$stage/SHA256SUMS" SHA256SUMS
)

echo "Built release artifacts in $PWD/dist:"
ls -la dist
