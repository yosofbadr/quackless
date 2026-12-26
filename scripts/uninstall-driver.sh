#!/bin/bash
# Removes QuacklessMic.driver from /Library/Audio/Plug-Ins/HAL and restarts coreaudiod.
set -euo pipefail
target="/Library/Audio/Plug-Ins/HAL/QuacklessMic.driver"
if [ -d "$target" ]; then
  sudo rm -rf "$target"
  sudo killall -9 coreaudiod || true
  echo "Removed $target"
else
  echo "QuacklessMic.driver is not installed"
fi
