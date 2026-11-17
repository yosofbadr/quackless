#!/bin/bash
# Removes Quackless, its login item, its settings and its permission.
set -euo pipefail
app="$HOME/Applications/Quackless.app"
"$app/Contents/Helpers/quackless" login-off >/dev/null 2>&1 || true
"$(dirname "$0")/stop.sh"
rm -rf "$app" "$HOME/Library/Application Support/Quackless"
if [ -L "$HOME/.local/bin/quackless" ]; then rm -f "$HOME/.local/bin/quackless"; fi
tccutil reset AudioCapture io.github.yosofbadr.quackless >/dev/null 2>&1 || true
echo "Quackless removed"
