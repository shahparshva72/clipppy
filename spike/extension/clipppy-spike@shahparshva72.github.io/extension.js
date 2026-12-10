// Phase 0 spike: prove the GNOME Shell side of Clipppy works.
//  - watch clipboard ownership changes (Meta.Selection 'owner-changed')
//  - read the content via transfer_async and push it to the app over D-Bus
//  - expose SetClipboard / Paste / GetClipboardText for the app to call
//  - register the Super+Shift+V keybinding

import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as Config from 'resource:///org/gnome/shell/misc/config.js';

const APP_NAME = 'io.github.shahparshva72.Clipppy';
const APP_PATH = '/io/github/shahparshva72/Clipppy';
const APP_IFACE = 'io.github.shahparshva72.Clipppy';

const EXT_NAME = 'io.github.shahparshva72.Clipppy.Extension';
const EXT_PATH = '/io/github/shahparshva72/Clipppy/Extension';

const EXT_XML = `
<node>
  <interface name="io.github.shahparshva72.Clipppy.Extension">
    <method name="Ping"><arg type="s" direction="out" name="info"/></method>
    <method name="SetClipboard">
      <arg type="s" direction="in" name="mime"/>
      <arg type="ay" direction="in" name="data"/>
    </method>
    <method name="GetClipboardText"><arg type="s" direction="out" name="text"/></method>
    <method name="Paste"/>
    <!-- spike/test only: press Ctrl+C, like a user copying -->
    <method name="Copy"/>
    <!-- spike/test only: focus a window by title, like a user clicking it -->
    <method name="FocusWindow">
      <arg type="s" direction="in" name="title"/>
      <arg type="b" direction="out" name="focused"/>
    </method>
    <property name="KeybindingAction" type="u" access="read"/>
  </interface>
</node>`;

// Preferred formats, best first. Anything else we only note by mime list.
const WANTED_MIMES = [
    'image/png',
    'text/plain;charset=utf-8',
    'UTF8_STRING',
    'text/plain',
];
const SECRET_HINT = 'x-kde-passwordManagerHint';
const MAX_BYTES = 20 * 1024 * 1024;

export default class ClipppySpike extends Extension {
    enable() {
        this._selection = global.display.get_selection();
        this._ownerId = this._selection.connect('owner-changed',
            (_sel, type, _source) => this._onOwnerChanged(type));

        this._dbus = Gio.DBusExportedObject.wrapJSObject(EXT_XML, this);
        this._dbus.export(Gio.DBus.session, EXT_PATH);
        this._nameId = Gio.bus_own_name_on_connection(Gio.DBus.session,
            EXT_NAME, Gio.BusNameOwnerFlags.NONE, null, null);

        this._settings = this.getSettings();
        this.KeybindingAction = Main.wm.addKeybinding('toggle-history',
            this._settings, Meta.KeyBindingFlags.NONE,
            Shell.ActionMode.NORMAL | Shell.ActionMode.OVERVIEW,
            () => this._callApp('Toggle', null));

        // GNOME 51 removed Clutter.get_default_backend(); newer shells reach the
        // backend through the stage's context.
        const backend = global.stage.context?.get_backend?.() ??
            Clutter.get_default_backend();
        this._vkbd = backend.get_default_seat()
            .create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);

        console.log(`[clipppy-spike] enabled, keybinding action=${this.KeybindingAction}`);
    }

    disable() {
        Main.wm.removeKeybinding('toggle-history');
        this._selection.disconnect(this._ownerId);
        Gio.bus_unown_name(this._nameId);
        this._dbus.unexport();
        this._vkbd = null;
        this._dbus = null;
        this._settings = null;
        this._selection = null;
    }

    // ---- capture ---------------------------------------------------------

    _onOwnerChanged(type) {
        if (type !== Meta.SelectionType.SELECTION_CLIPBOARD)
            return;

        const mimes = this._selection.get_mimetypes(type) ?? [];
        if (mimes.length === 0)
            return; // clipboard cleared (e.g. owner app exited)

        const source = this._focusedAppId();
        if (mimes.includes(SECRET_HINT)) {
            console.log(`[clipppy-spike] skipped secret copy from ${source}`);
            return;
        }

        const mime = WANTED_MIMES.find(m => mimes.includes(m));
        if (!mime) {
            this._push(mimes, '', new Uint8Array(0), source);
            return;
        }

        const stream = Gio.MemoryOutputStream.new_resizable();
        this._selection.transfer_async(type, mime, -1, stream, null, (sel, res) => {
            try {
                sel.transfer_finish(res);
                stream.close(null);
                const bytes = stream.steal_as_bytes();
                if (bytes.get_size() > MAX_BYTES) {
                    console.log(`[clipppy-spike] skipped ${bytes.get_size()} byte copy`);
                    return;
                }
                this._push(mimes, mime, bytes.toArray(), source);
            } catch (e) {
                console.warn(`[clipppy-spike] transfer failed: ${e.message}`);
            }
        });
    }

    _focusedAppId() {
        const app = Shell.WindowTracker.get_default().focus_app;
        if (app?.get_id())
            return app.get_id();
        return global.display.focus_window?.get_wm_class() ?? '';
    }

    _push(mimes, mime, data, source) {
        const params = new GLib.Variant('(sassays)', [
            'gnome-shell', mimes, mime, data, source,
        ]);
        this._callApp('PushItem', params);
    }

    _callApp(method, params) {
        Gio.DBus.session.call(APP_NAME, APP_PATH, APP_IFACE, method, params,
            null, Gio.DBusCallFlags.NO_AUTO_START, 2000, null, (conn, res) => {
                try {
                    conn.call_finish(res);
                } catch (e) {
                    console.log(`[clipppy-spike] ${method} not delivered: ${e.message}`);
                }
            });
    }

    // ---- D-Bus methods called by the app -----------------------------------

    Ping() {
        return `clipppy-spike on gnome-shell ${Config.PACKAGE_VERSION}`;
    }

    SetClipboard(mime, data) {
        const clipboard = St.Clipboard.get_default();
        if (mime.startsWith('text/'))
            clipboard.set_text(St.ClipboardType.CLIPBOARD, new TextDecoder().decode(data));
        else
            clipboard.set_content(St.ClipboardType.CLIPBOARD, mime, new GLib.Bytes(data));
    }

    GetClipboardTextAsync(params, invocation) {
        St.Clipboard.get_default().get_text(St.ClipboardType.CLIPBOARD, (_c, text) => {
            invocation.return_value(new GLib.Variant('(s)', [text ?? '']));
        });
    }

    FocusWindow(title) {
        // The session starts in the Activities overview, which takes all keyboard
        // input. Leave it first, like a user would.
        if (Main.overview.visible || Main.overview.animationInProgress) {
            Main.overview.hide();
            console.log(`[clipppy-spike] FocusWindow(${title}): leaving overview first`);
            return false;
        }
        const win = global.get_window_actors().map(a => a.meta_window)
            .find(w => w.get_title() === title);
        if (win)
            Main.activateWindow(win);
        const focus = global.display.focus_window;
        console.log(`[clipppy-spike] FocusWindow(${title}) found=${Boolean(win)} now focused=${focus?.get_title()} key_focus=${global.stage.key_focus}`);
        return Boolean(win) && focus === win;
    }

    Paste() {
        this._pressCtrl(Clutter.KEY_v);
    }

    Copy() {
        this._pressCtrl(Clutter.KEY_c);
    }

    _pressCtrl(keyval) {
        const t = GLib.get_monotonic_time();
        this._vkbd.notify_keyval(t, Clutter.KEY_Control_L, Clutter.KeyState.PRESSED);
        this._vkbd.notify_keyval(t, keyval, Clutter.KeyState.PRESSED);
        this._vkbd.notify_keyval(t, keyval, Clutter.KeyState.RELEASED);
        this._vkbd.notify_keyval(t, Clutter.KEY_Control_L, Clutter.KeyState.RELEASED);
    }
}
