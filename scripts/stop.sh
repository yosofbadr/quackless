#!/bin/bash
# Stops the installed app and waits for it to go.
set -euo pipefail
process="$HOME/Applications/Quackless.app/Contents/MacOS/Quackless"
pkill -TERM -f "^$process" 2>/dev/null || true
for _ in {1..50}; do
  pgrep -f "^$process" >/dev/null || exit 0
  sleep 0.1
done
echo "Quackless did not stop" >&2
exit 1
