#!/bin/bash
# Redraws AppIcon.icns and the Raycast icon. Run it after changing QuacklessIcon.swift or render-icons/main.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/AppIcon.iconset"
swiftc -o "$work/render" Sources/Quackless/QuacklessIcon.swift scripts/render-icons/main.swift
"$work/render" "$work/AppIcon.iconset" raycast/assets/icon.png
iconutil --convert icns --output AppIcon.icns "$work/AppIcon.iconset"
