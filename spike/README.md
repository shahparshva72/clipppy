# Phase 0 spike: GNOME Shell clipboard capture

Throwaway code that checks whether the planned architecture works (see `../PLAN.md` §9, Phase 0).
None of it ships. The real extension and app will be written in Phases 1–2, using what was learned here.

## What's here

| File | Purpose |
|---|---|
| `extension/clipppy-spike@…/extension.js` | Minimal extension: capture via `Meta.Selection`, push to the app over D-Bus, `SetClipboard`, `Paste`, the Super+Shift+V keybinding. `Copy` and `FocusWindow` are test-only. |
| `receiver.py` | Stands in for the app: owns `io.github.shahparshva72.Clipppy` on D-Bus and logs every `PushItem` as JSON. |
| `owner.py`, `paste_target.py` | GTK test apps: one copies on Ctrl+C and then hides its window; the other logs what gets pasted into it. |
| `run-headless.sh` / `headless-inner.sh` | Starts an **isolated headless GNOME Shell** with its own D-Bus session, dconf and extension directory, then runs 9 checks. The real desktop is not touched and no logout is needed. |
| `test-in-container.sh N` | Runs the same checks against Fedora N's GNOME Shell in a podman container. |

```sh
./run-headless.sh                 # against this machine's GNOME Shell
./test-in-container.sh 41         # against Fedora 41 / GNOME 47
```

## Results

| Check | GNOME 51.1 (Fedora 45, this machine) | GNOME 47.10 (Fedora 41, container) |
|---|---|---|
| Extension loads, D-Bus `Ping` | ✅ | ✅ |
| Capture text copied by `wl-copy` | ✅ | ✅ |
| Capture text copied by a GTK app (with source app) | ✅ | ✅ |
| Clipboard stays available after the owning app hides its window | ✅ | ✅ |
| Capture `image/png`, byte-exact | ✅ | ✅ |
| Copy marked `x-kde-passwordManagerHint` is skipped | ✅ | ✅ |
| App → extension `SetClipboard` over D-Bus | ✅ | ✅ |
| `Paste()` types Ctrl+V into the focused app (virtual keyboard) | ✅ | ✅ |
| Super+Shift+V keybinding registers | ✅ | ✅ |

GNOME 51: 9/9 passed in each of 3 consecutive runs. GNOME 47: 9/9 passed in each of 2 runs.
**The same extension code works on both ends of the supported range** (Fedora 41 to 45).

## Findings that affect the real build

1. **`Clutter.get_default_backend()` no longer exists in GNOME 51** (it crashed the first version). Get the seat through
   `global.stage.context.get_backend()`, falling back to the old call on older shells. This is the kind of
   API change the "keep the extension small" rule is meant to limit.
2. **The extension's own `SetClipboard` also fires `owner-changed`**, so whatever Clipppy puts back is
   captured again. That's what we want: dedupe-by-hash moves the item to the top of the history, so "most
   recently used" ordering comes for free. The app must not treat it as a new item.
3. **GNOME only accepts a clipboard write that follows real user input** (a key or click serial). A focused
   window that sets the clipboard without any input is silently ignored. This doesn't affect real use,
   since users copy with Ctrl+C or a menu click, but the tests have to simulate a keypress.
4. **The session starts in the Activities overview**, which takes all keyboard input. Auto-paste must
   only run after the popup has closed and the previous window has focus again.
5. **Apps without a `.desktop` file show up as `window:N`** in `Shell.WindowTracker`. Real apps report
   IDs like `org.mozilla.firefox.desktop`, which the app-exclusion list will match against. The real
   extension should also send `wm_class` as a fallback.
6. Reading the clipboard with `Meta.Selection.transfer_async` into a `Gio.MemoryOutputStream` handles
   text and images the same way, so no per-type code is needed in the extension.

## Still to check on the real desktop (needs a log out and back in)

- Super+Shift+V actually fires from a physical keyboard (registration was confirmed headlessly).
- Source app IDs for real apps (Firefox, Terminal, Files).
- Copying files in Files (`x-special/gnome-copied-files`) and rich text from LibreOffice.

## Testing GNOME Shell in a container

`test-in-container.sh` needs three workarounds for a bare container, none of which matter on a real
desktop: a system D-Bus, no `/run/systemd/seats` (otherwise the shell assumes logind is running), and a
writable `/tmp/.X11-unix` (GNOME 47 starts Xwayland at launch). The CI install-tests in Phase 5 can reuse
this setup to run the extension against every supported Fedora release.
