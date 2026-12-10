#!/usr/bin/env bash
# Runs inside the private D-Bus session started by run-headless.sh.
set -uo pipefail
OUT="$1" HERE="$2" UUID="$3"
EXT=(--dest io.github.shahparshva72.Clipppy.Extension --object-path /io/github/shahparshva72/Clipppy/Extension)
IFACE=io.github.shahparshva72.Clipppy.Extension
export WAYLAND_DISPLAY=clipppy-spike-$$ GTK_A11Y=none NO_AT_BRIDGE=1
pass=0; fail=0
ok()   { echo "PASS  $*"; pass=$((pass+1)); }
bad()  { echo "FAIL  $*"; fail=$((fail+1)); }
wait_for() { # wait_for <seconds> <command...>
  local n=$(( $1 * 10 )); shift
  for _ in $(seq "$n"); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done; return 1; }
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null; wait 2>/dev/null; }
trap cleanup EXIT

gsettings set org.gnome.shell enabled-extensions "['$UUID']"
gsettings set org.gnome.shell disable-user-extensions false

python3 "$HERE/receiver.py" >"$OUT/receiver.log" 2>&1 & pids+=($!)
gnome-shell --headless --virtual-monitor 1280x800 --wayland-display "$WAYLAND_DISPLAY" \
  >"$OUT/shell.log" 2>&1 & pids+=($!)

if wait_for 30 gdbus call --session "${EXT[@]}" --method $IFACE.Ping; then
  ok "extension loaded: $(gdbus call --session "${EXT[@]}" --method $IFACE.Ping)"
else
  bad "extension did not come up (see $OUT/shell.log)"; exit 1
fi

pushes() { grep -c '"event": "push"' "$OUT/receiver.log"; }
last_push() { grep '"event": "push"' "$OUT/receiver.log" | tail -1; }
more_pushes_than() { [ "$(pushes)" -gt "$1" ]; }
expect_push() { # expect_push <count-before> <label> <grep-pattern>
  local before=$1 label=$2 pat=$3
  if wait_for 5 more_pushes_than "$before" && last_push | grep -q -- "$pat"; then
    ok "$label: $(last_push | cut -c1-220)"
  else bad "$label (last push: $(last_push | cut -c1-220))"; fi; }
focus() { gdbus call --session "${EXT[@]}" --method $IFACE.FocusWindow "$1" | grep -q true; }
clip_text() { gdbus call --session "${EXT[@]}" --method $IFACE.GetClipboardText; }
# start_owner <title> <args...>: run owner.py, focus its window and press Ctrl+C (like a user)
start_owner() { local t=$1; shift
  python3 "$HERE/owner.py" "$t" "$@" >"$OUT/owner-$t.log" 2>&1 & pids+=($!)
  wait_for 10 grep -q mapped "$OUT/owner-$t.log" && wait_for 5 focus "$t" || return 1
  for _ in 1 2 3; do  # the headless shell sometimes drops a first synthetic keypress
    sleep 0.3; gdbus call --session "${EXT[@]}" --method $IFACE.Copy >/dev/null
    wait_for 1 grep -q gtk-set "$OUT/owner-$t.log" && return 0
  done; return 1; }
retries=0

# The shell starts in the overview; FocusWindow leaves it (any title works for that).
for _ in $(seq 50); do gdbus call --session "${EXT[@]}" --method $IFACE.FocusWindow none >/dev/null;   grep -q "leaving overview" "$OUT/shell.log" && break; sleep 0.1; done
sleep 1

# 1. text copied by another client (wl-copy)
n=$(pushes)
for _ in 1 2 3; do  # wl-copy's focus trick is timing-sensitive in a headless shell
  wl-copy "hello from wl-copy" & pids+=($!)
  wait_for 3 more_pushes_than "$n" && break; retries=$((retries+1))
done
expect_push "$n" "capture text from wl-copy" '"preview": "hello from wl-copy"'

# 2. text from a GTK app; then it hides its window: ownership must survive
n=$(pushes); start_owner textapp text "owned by hidden gtk window"
expect_push "$n" "capture text from a GTK app" '"preview": "owned by hidden gtk window"'
wait_for 5 grep -q gtk-hidden "$OUT/owner-textapp.log"; sleep 1
got=$(clip_text)
[[ "$got" == *"owned by hidden gtk window"* ]] && ok "hidden GTK window still owns clipboard" \
  || bad "hidden GTK window lost clipboard (got $got)"

# 3. image copy
PNG=$(find /usr/share/icons/hicolor -name '*.png' -size +2k | head -1)
n=$(pushes); start_owner imageapp png "$PNG"
expect_push "$n" "capture image/png ($(stat -c%s "$PNG") bytes on disk)" "\"mime\": \"image/png\", \"size\": $(stat -c%s "$PNG")"

# 4. password-manager hint must be skipped
n=$(pushes); start_owner secretapp text "hunter2" --secret
wait_for 5 grep -q gtk-set "$OUT/owner-secretapp.log"; sleep 1
if [ "$(pushes)" -eq "$n" ] && grep -q "skipped secret" "$OUT/shell.log"; then ok "secret copy skipped (clipboard now: $(clip_text))"
else bad "secret copy not skipped ($(last_push | cut -c1-150))"; fi

# 5. app asks the extension to set the clipboard
gdbus call --session "${EXT[@]}" --method $IFACE.SetClipboard "text/plain;charset=utf-8" \
  "$(python3 -c 'print(list(b"set via extension"))')" >/dev/null
got=$(clip_text)
[[ "$got" == *"set via extension"* ]] && ok "SetClipboard over D-Bus" || bad "SetClipboard (got $got)"

# 6. auto-paste with the virtual keyboard into the focused entry
python3 "$HERE/paste_target.py" >"$OUT/paste.log" 2>&1 & pids+=($!)
wait_for 10 grep -q mapped "$OUT/paste.log"; wait_for 5 focus "clipppy paste target"; sleep 0.5
gdbus call --session "${EXT[@]}" --method $IFACE.Paste >/dev/null
if wait_for 5 grep -q '"text": "set via extension"' "$OUT/paste.log"; then ok "Paste() typed Ctrl+V into focused app"
else bad "Paste() (paste.log: $(tail -2 "$OUT/paste.log" | tr '\n' ' '))"; fi

# 7. keybinding registered
act=$(gdbus call --session "${EXT[@]}" --method org.freedesktop.DBus.Properties.Get $IFACE KeybindingAction)
[[ "$act" =~ uint32\ ([1-9][0-9]*) ]] && ok "Super+Shift+V keybinding registered ($act)" || bad "keybinding ($act)"

echo; echo "passed=$pass failed=$fail (wl-copy retries: $retries)"
grep -E "clipppy-spike|JS ERROR|Extension $UUID" "$OUT/shell.log" | head -20 >"$OUT/extension-lines.log"
[ "$fail" -eq 0 ]
