#!/usr/bin/env python3
"""Spike helper: put content on the clipboard from a GTK window, hide it, stay alive.

  owner.py TITLE text TEXT [--secret]   text (optionally with x-kde-passwordManagerHint)
  owner.py TITLE png FILE               image/png
The clipboard is set when the window receives Ctrl+C, as when a user copies.
Prints JSON lines: gtk-set, gtk-hidden.
"""
import json
import sys

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk  # noqa: E402

title, kind, value = sys.argv[1:4]
secret = "--secret" in sys.argv


def log(event, **f):
    print(json.dumps({"event": event, **f}), flush=True)


def provider():
    if kind == "png":
        with open(value, "rb") as f:
            return Gdk.ContentProvider.new_for_bytes("image/png", GLib.Bytes.new(f.read()))
    parts = [Gdk.ContentProvider.new_for_bytes("text/plain;charset=utf-8", GLib.Bytes.new(value.encode()))]
    if secret:
        parts.append(Gdk.ContentProvider.new_for_bytes("x-kde-passwordManagerHint", GLib.Bytes.new(b"secret")))
    return Gdk.ContentProvider.new_union(parts)


def activate(app):
    win = Gtk.ApplicationWindow(application=app, title=title)
    win.set_default_size(200, 100)
    done = False

    def on_key(_ctl, keyval, _code, state):
        nonlocal done
        if done or keyval != Gdk.KEY_c or not state & Gdk.ModifierType.CONTROL_MASK:
            return False
        done = True
        win.get_clipboard().set_content(provider())
        log("gtk-set", kind=kind, secret=secret)
        GLib.timeout_add(500, hide)
        return True

    def hide():
        win.set_visible(False)
        log("gtk-hidden")
        return False

    keys = Gtk.EventControllerKey()
    keys.connect("key-pressed", on_key)
    win.add_controller(keys)
    win.connect("map", lambda *_: log("mapped"))
    win.present()
    app.hold()


app = Gtk.Application(application_id="io.github.shahparshva72.ClipppySpikeOwner",
                      flags=Gio.ApplicationFlags.NON_UNIQUE)
app.connect("activate", activate)
app.run([sys.argv[0]])
