#!/bin/bash
# Installs QuacklessMic.driver into /Library/Audio/Plug-Ins/HAL and restarts coreaudiod.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source="$here/../build/QuacklessMic.driver"
if [ ! -d "$source" ]; then
  "$here/build-driver.sh"
fi
target="/Library/Audio/Plug-Ins/HAL/QuacklessMic.driver"
sudo rm -rf "$target"
sudo cp -R "$source" "$target"
sudo chown -R root:wheel "$target"
sudo killall -9 coreaudiod || true
echo "Installed $target"
