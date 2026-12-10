# Clipppy — Clipboard History Manager for Fedora

## 1. Goals

- Reliable clipboard history on **Fedora Workstation (GNOME, Wayland)**, the default for nearly all Fedora installs.
- Also work on **Fedora KDE / Sway / other spins** and on X11 sessions, with less effort spent there.
- Supported range: **Fedora 41 to 45+** (GNOME 47 to 51, Python 3.13+, GTK 4.16+, libadwaita 1.6+). The minimum will be confirmed in Phase 0.
- Install with one `dnf install`. Uses only distro packages: no pip, no npm, no bundled runtimes.
- Private by default: all data stays local, password-manager copies are skipped, history can be paused, and the database is readable only by you.

**Non-goals for v1:** cloud sync, Flatpak packaging (the sandbox can't watch the clipboard), and syncing the primary selection (middle-click paste).

## 2. The key constraint (checked on this machine)

| Check | Result |
|---|---|
| OS / session | Fedora 45, GNOME Shell 51.1, Wayland |
| `wl-paste --watch` | **Fails:** "requires a compositor that supports the data-control protocol" |
| PyGObject + GTK 4.24 + libadwaita 1.10 + SQLite FTS5 | All present |
| Rust / meson | Not installed (meson is one `dnf install` away) |

On GNOME Wayland, **only GNOME Shell itself can see clipboard changes made in other apps.** A normal GTK app is told about changes only while its window has focus. Every working GNOME clipboard manager (GPaste, Clipboard Indicator) uses a **GNOME Shell extension** for this reason.

On KDE Plasma 6, Sway, Hyprland and similar desktops, the `ext-data-control` / `wlr-data-control` protocol works, so `wl-paste --watch` (or a native client) is enough there.

**So capture is pluggable, with one capture backend per desktop. Everything else is shared.**

## 3. Architecture

```
┌─────────────────────── GNOME Shell process ───────────────────────┐
│  clipppy@shahparshva72.github.io extension (GJS, kept small)                             │
│   • Meta.Selection 'owner-changed'  → read mimetypes + data         │
│   • records the focused app (wm_class) as the source               │
│   • global hotkey (Super+Shift+V) → D-Bus Toggle()                  │
│   • top-bar indicator menu (recent items, pins, pause, open)        │
│   • SetClipboard(id) / optional auto-paste (virtual Ctrl+V)         │
└───────────────┬────────────────────────────────────────────────────┘
                │ session D-Bus: io.github.shahparshva72.Clipppy
┌───────────────▼────────────────────────────────────────────────────┐
│  clipppy (Python, PyGObject, Adw.Application, single instance)     │
│   ├─ core/      storage (SQLite + FTS5), dedupe, retention, filters │
│   ├─ capture/   backends: gnome_ext | wl_datacontrol | x11          │
│   ├─ dbus/      service API (used by extension, CLI, UI)            │
│   ├─ ui/        popup window: search, list, preview, pins          │
│   └─ prefs/     Adw.PreferencesDialog, backed by GSettings          │
│  Runs as a systemd --user service; the window is shown on demand   │
└────────────────────────────────────────────────────────────────────┘
   clipppy CLI:  list | search | copy <id> | clear | pause | toggle
```

### Key decisions

| Decision | Choice | Why |
|---|---|---|
| Language for the app | **Python 3 + PyGObject, GTK 4, libadwaita** | Already on every Fedora Workstation, so there are no new dependencies and it's fast to build. Rust isn't installed and would add a lot of packaging work. |
| Language for the extension | GJS (ES modules) | Required by GNOME Shell. |
| Processes | One long-running app process that acts as both daemon and UI | Avoids two-process IPC. The window opens instantly because the process is already running. It also keeps the clipboard owner alive after the window hides, which Wayland needs. |
| Storage | SQLite in `~/.local/share/clipppy/history.db` (mode 0600). Images go in `blobs/<sha256>.png`. | Standard library, FTS5 for search, safe if the process crashes. |
| Settings | GSettings schema | Native. Readable by both the extension and the app. |
| Build / install | **meson** | The GNOME standard. Installs the schema, .desktop file, icons, D-Bus service and systemd unit in one step. |
| Distribution | **GitHub Releases** (RPM files) + a **dnf repo on GitHub Pages** | Everything stays on GitHub: no extra accounts. The dnf repo means `dnf upgrade` picks up new versions. |
| Python install location | `/usr/share/clipppy/` (not site-packages), loaded by a launcher script | Lets **one noarch RPM work on every Fedora release** even though each one has a different Python version (3.13 on F41, 3.15 on F45). |

### Why the extension stays small

The GNOME Shell extension API changes with almost every release; the switch to ES modules in GNOME 45 broke every extension. So the extension only does three things: **capture, hotkey, and set clipboard / paste**. All logic lives in the Python app, which is stable across Fedora releases. The extension uses only long-standing APIs (`Meta.Selection`, `St.Clipboard`, `Main.wm.addKeybinding`, `Clutter` virtual input device) and its `metadata.json` lists every tested `shell-version`.

## 4. Data model

```sql
items(
  id INTEGER PRIMARY KEY,
  kind TEXT,            -- text | image | files | html
  text TEXT,            -- plain text (or a summary for images/files)
  mime TEXT,            -- primary mime type
  payload BLOB NULL,    -- rich data (html, uri-list); images live in blobs/
  hash TEXT UNIQUE,     -- sha256 of normalized content, used for dedupe
  source_app TEXT,      -- wm_class when known
  pinned INTEGER DEFAULT 0,
  created_at INTEGER, last_used_at INTEGER, use_count INTEGER
)
items_fts USING fts5(text, content='items')   -- kept in sync by triggers
```

- **Dedupe:** copying something that is already in history moves it to the top instead of adding a duplicate.
- **Retention (configurable):** keep at most N items (default 500) and/or drop items older than X days. Pinned items are never pruned.
- **Size caps:** text up to 1 MB, images up to 20 MB. Anything larger is skipped and logged.
- **Supported mime types:** `text/plain;charset=utf-8`, `text/html`, `image/png` (other image types are converted), and `text/uri-list` / `x-special/gnome-copied-files` for copied files.

## 5. Privacy and safety

- Skip any copy whose offered mime types include `x-kde-passwordManagerHint` (KeePassXC and others set this).
- App exclusion list, matched against `source_app` (defaults: KeePassXC, Bitwarden, 1Password, Seahorse).
- Optional regex filters to skip text that looks like a secret (e.g. `^ghp_`, `^sk-`, long hex or base64 strings). These are off by default and can be enabled in Preferences.
- "Pause history" toggle in the popup, the CLI and the extension.
- Optional: clear unpinned items on logout or after N minutes.
- Nothing is sent over the network. The D-Bus API is on the session bus only, so other users can't reach it.

## 6. Features

**v1.0 (MVP)**
- Background capture on GNOME Wayland (extension) and on data-control compositors (`wl-paste --watch`).
- Popup opened with Super+Shift+V: search box with focus, keyboard navigation, Enter to copy, Shift+Enter to copy as plain text, Delete to remove, Ctrl+P to pin.
- Text and image items, with thumbnails for images.
- Pins, dedupe, retention, pause, exclusions, password-manager hint.
- CLI (`clipppy list/search/copy/clear/pause/toggle`).
- Preferences: history size, shortcut, exclusions, auto-paste on/off, show/hide top-bar icon, theme following the system.
- **Top-bar menu (GNOME):** a clipboard icon in the top bar. Clicking it shows the 10 most recent items and the pinned items; click an item to copy it. Also has Pause history, Clear history, Open Clipppy (the full popup) and Preferences. The icon dims while history is paused. It gets its data from the app over the same D-Bus API, so the logic isn't duplicated in the extension.

**v1.1+**
- Auto-paste into the previous window after selecting an item (via the extension's virtual keyboard; it can't be done from a normal app on Wayland).
- Copied files and HTML/rich text.
- Snippets: saved text with names.
- Export/import history as JSON.
- Optional encryption at rest (key stored in GNOME Keyring via libsecret).

## 7. Capture backends in detail

| Backend | When it's used | How it works |
|---|---|---|
| `gnome_ext` | `XDG_CURRENT_DESKTOP` contains GNOME and the extension responds on D-Bus | Extension calls `PushItem(mimes, data, source_app)`. The app checks the version the extension reports. |
| `wl_datacontrol` | Wayland and the compositor supports data-control (KDE 6, Sway, Hyprland) | Run `wl-paste --watch clipppy --ingest`. Later this could be replaced by a native client. |
| `x11` | X11 session | `Gdk.Clipboard` `changed` signal, which works for unfocused apps on X11. |
| none | GNOME with the extension disabled | Show a banner in the popup: "Enable the Clipppy GNOME extension", with a button that runs `gnome-extensions enable …`. |

The backend is chosen at startup and shown in Preferences → About, so problems are easy to diagnose.

**Setting the clipboard:** on GNOME the extension sets it through `St.Clipboard` (this is reliable even after the popup closes). On other desktops the app sets it while its window has focus, keeps ownership after hiding, and uses `wl-copy` as a fallback.

## 8. Project layout

```
clipppy/
├── meson.build, meson_options.txt
├── clipppy/                       # Python package
│   ├── main.py  application.py
│   ├── core/  (store.py, models.py, filters.py, retention.py)
│   ├── capture/ (base.py, gnome_ext.py, wl_datacontrol.py, x11.py)
│   ├── dbus/  (service.py, interface.xml)
│   ├── ui/    (window.py, row.py, preview.py, prefs.py, *.blp or *.ui)
│   └── cli.py
├── extension/clipppy@shahparshva72.github.io/
│   ├── metadata.json  extension.js  prefs.js (optional)
├── data/
│   ├── io.github.shahparshva72.Clipppy.desktop.in
│   ├── io.github.shahparshva72.Clipppy.gschema.xml
│   ├── io.github.shahparshva72.Clipppy.service.in       # D-Bus activation
│   ├── clipppy.service.in                         # systemd --user unit
│   ├── icons/  metainfo.xml
├── packaging/clipppy.spec
├── tests/  (test_store.py, test_filters.py, test_dbus.py)
└── PLAN.md
```

The app ID is `io.github.shahparshva72.Clipppy` and the extension UUID is `clipppy@shahparshva72.github.io`, both based on the GitHub repo `github.com/shahparshva72/clipppy`.

## 9. Phased roadmap

### Phase 0: Spike (about 1 day) ⚠️ do first
- Write a minimal extension that logs `owner-changed` and reads text and image data through `Meta.Selection.transfer_async` on GNOME 51.
- Send the data over D-Bus to a 30-line Python receiver.
- Confirm that a hidden GTK window keeps clipboard ownership on Wayland, and that the extension can set the clipboard and synthesize Ctrl+V.
- Confirm which GNOME versions the extension APIs work on (check GNOME 47 in a Fedora 41 VM).
- **Exit criterion:** copy in Firefox appears in the receiver, and the receiver can put it back on the clipboard.

### Phase 1: Core and D-Bus (2 to 3 days)
- `store.py` with schema migrations (`PRAGMA user_version`), dedupe, FTS5 search, retention, and blob storage.
- `filters.py`: password hint, app exclusions, regexes, size caps.
- D-Bus service: `PushItem`, `List(offset, limit)`, `Search(q)`, `Get(id)`, `Activate(id, as_plain)`, `Delete`, `Pin`, `Clear(keep_pinned)`, `SetPaused`, `Toggle`, plus signals `ItemAdded` and `ItemRemoved`.
- CLI on top of the same API.
- pytest coverage for store and filters; a D-Bus test run under `dbus-run-session`.

### Phase 2: GNOME extension (3 days)
- Capture, hotkey (default Super+Shift+V, which doesn't conflict with GNOME's Super+V notification shortcut), activate and paste.
- Top-bar indicator: a `PanelMenu.Button` with a `PopupMenu` built from `List(0, 10)` and pinned items, refreshed when `ItemAdded`/`ItemRemoved` arrive. Includes Pause, Clear, Open and Preferences. Shown or hidden by a GSettings key.
- Reconnect if the app restarts. Queue items in memory, up to a small limit, while the app is down.
- `metadata.json` lists GNOME 47 to 51. Test in a nested shell: `dbus-run-session gnome-shell --devkit` (GNOME 49+) or `--nested` (older).

### Phase 3: UI (3 to 4 days)
- `Adw.ApplicationWindow`, a small borderless popup centered by the compositor (Wayland doesn't allow apps to position windows).
- `Gtk.SearchEntry` at the top, with a `Gtk.ListView` and `Gio.ListStore` model for fast handling of large histories.
- Rows show an icon or thumbnail, a single-line preview, the source app and a relative time.
- Esc or losing focus hides the window. The window opens with the search box focused.
- Preferences dialog backed by GSettings. Shows a banner when the extension is missing.

### Phase 4: Other desktops (1 to 2 days)
- `wl_datacontrol` backend (KDE Plasma 6, Sway). `x11` backend.
- On KDE, offer a global shortcut through a .desktop action and recommend disabling Klipper.

### Phase 5: Packaging and GitHub releases (2 to 3 days)
- meson installs the Python package into `/usr/share/clipppy/`, plus a `/usr/bin/clipppy` launcher, the schema, .desktop file, metainfo, icons, D-Bus service file and `clipppy.service` (systemd user unit).
- `packaging/clipppy.spec` builds a single **noarch** RPM. It installs the extension to `/usr/share/gnome-shell/extensions/`. Requires: `python3 >= 3.13, python3-gobject, gtk4, libadwaita, wl-clipboard`.
- **GitHub Actions** (`.github/workflows/release.yml`), triggered by pushing a `v*` tag:
  1. Build the SRPM and RPM in a `fedora:41` container (the oldest supported release).
  2. Install-test the RPM in `fedora:41`, `42`, `43`, `44`, `45` and `rawhide` containers: run `clipppy --version`, validate the GSettings schema and check the extension metadata.
  3. Create a GitHub Release with the `.rpm` and `.src.rpm` attached and changelog notes.
  4. Regenerate the dnf repo with `createrepo_c` and publish it to the `gh-pages` branch at `https://shahparshva72.github.io/clipppy/`.
- **CI** (`ci.yml`) runs on every push and PR: ruff, pytest, an `eslint` check of the extension, and a test RPM build.
- **How users install it:**
  ```sh
  # one-off install of a specific release
  sudo dnf install https://github.com/shahparshva72/clipppy/releases/latest/download/clipppy.noarch.rpm
  # or add the repo so that `dnf upgrade` gets updates
  sudo dnf config-manager addrepo --from-repofile=https://shahparshva72.github.io/clipppy/clipppy.repo
  sudo dnf install clipppy
  ```
- **Signing:** sign RPMs and repo metadata with a GPG key stored as a GitHub Actions secret, and publish the public key on Pages. Can come in v1.1; the repo starts with `gpgcheck=0`.
- First-run flow: `systemctl --user enable --now clipppy`, then enable the extension (it prompts the user once; GNOME requires that the user enable extensions themselves).
- `make dev-install` installs into `~/.local` for fast iteration.

### Phase 6: Hardening and polish (ongoing)
- Test matrix: Fedora 41, 43 and 45 VMs (GNOME Boxes) plus a KDE spin. The release workflow install-tests the RPM on every Fedora release.
- Edge cases to test: very large copies, rapid repeated copies, copies from apps that exit straight away (Wayland source lost), LibreOffice and Firefox rich text, screenshots (image/png), terminal copies, and suspend/resume.
- Measure memory use while idle (target under 60 MB) and popup open time (target under 100 ms).
- GNOME version upgrades: update `shell-version` and run the nested-shell smoke test on each new Fedora beta.

**Total estimate:** about 2 to 3 weeks of part-time work to reach v1.0.

## 10. Risks

| Risk | Mitigation |
|---|---|
| GNOME Shell API changes break the extension | Keep the extension small; use only long-standing APIs; test against each Fedora beta. |
| GNOME eventually adds data-control (or not) | The backend is pluggable: if `wl-paste --watch` starts working on GNOME, the extension becomes optional. |
| Shortcut clashes with another app's binding | Default is Super+Shift+V, which GNOME doesn't use; the shortcut can be changed in Preferences. |
| Top-bar menu breaks on GNOME's panel API changes | Keep the menu simple (only `PanelMenu`/`PopupMenu` basics); it can be turned off independently of capture. |
| Auto-paste is unreliable in some apps | Make it opt-in; copying to the clipboard always works. |
| Users must enable the extension themselves | Detect a missing extension and show a banner with a one-click enable button. |

## 11. Decisions

| Decision | Status |
|---|---|
| Default shortcut | ✅ **Super+Shift+V** |
| Minimum Fedora | ✅ **Fedora 41** (GNOME 47) |
| Top-bar menu | ✅ **In v1** |
| App ID | ✅ `io.github.shahparshva72.Clipppy` (extension UUID `clipppy@shahparshva72.github.io`) |
| Hosting / releases | ✅ `github.com/shahparshva72/clipppy`, with RPMs on GitHub Releases and a dnf repo on GitHub Pages |
