#!/bin/bash
# Installs Quackless for this user, opens it and adds it to the login items.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
app="$HOME/Applications/Quackless.app"
cli="$app/Contents/Helpers/quackless"
link="$HOME/.local/bin/quackless"
"$here/build-app.sh"
"$here/stop.sh"
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
rm -rf "$app"
mv "$here/../build/Quackless.app" "$app"
if [ -e "$link" ] && [ ! -L "$link" ]; then
  echo "Left the existing file at $link alone, so the quackless command was not installed" >&2
else
  ln -sfn "$cli" "$link"
  case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "Add ~/.local/bin to your PATH to use the quackless command" ;; esac
fi
open "$app"
for _ in {1..50}; do
  if "$cli" status >/dev/null 2>&1; then
    "$cli" login-on >/dev/null || echo "Could not add Quackless to the login items. Turn on Open at Login in its menu." >&2
    echo "Quackless is running"
    exit 0
  fi
  sleep 0.1
done
echo "Could not start Quackless" >&2
exit 1
