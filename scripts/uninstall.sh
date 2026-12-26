#!/bin/bash
# Removes Quackless, its login item, its settings and its permission.
set -euo pipefail
app="$HOME/Applications/Quackless.app"
"$app/Contents/Helpers/quackless" login-off >/dev/null 2>&1 || true
"$(dirname "$0")/stop.sh"
rm -rf "$app" "$HOME/Library/Application Support/Quackless"
if [ -L "$HOME/.local/bin/quackless" ]; then rm -f "$HOME/.local/bin/quackless"; fi
tccutil reset AudioCapture io.github.yosofbadr.quackless >/dev/null 2>&1 || true
tccutil reset Microphone io.github.yosofbadr.quackless >/dev/null 2>&1 || true
if [ -d "/Library/Audio/Plug-Ins/HAL/QuacklessMic.driver" ]; then
  echo "To also remove the virtual microphone driver, run ./scripts/uninstall-driver.sh"
fi
echo "Quackless removed"
