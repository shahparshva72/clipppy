#!/usr/bin/env bash
# Phase 0 spike: run the extension in an isolated headless GNOME Shell and check
# capture, set-clipboard, hidden-window ownership, secret skipping, paste and keybinding.
# Uses its own D-Bus session, dconf and extension dir; the real desktop is untouched.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
UUID="clipppy-spike@shahparshva72.github.io"
OUT="${1:-$(mktemp -d)}"
mkdir -p "$OUT/config" "$OUT/data/gnome-shell/extensions"
cp -r "$HERE/extension/$UUID" "$OUT/data/gnome-shell/extensions/"
glib-compile-schemas "$OUT/data/gnome-shell/extensions/$UUID/schemas"
echo "logs in $OUT"

export XDG_CONFIG_HOME="$OUT/config" XDG_DATA_HOME="$OUT/data"
exec dbus-run-session -- bash "$HERE/headless-inner.sh" "$OUT" "$HERE" "$UUID"
