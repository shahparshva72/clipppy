#!/usr/bin/env python3
"""Spike helper: a focused text entry that logs whatever gets pasted into it."""
import json

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import Gio, Gtk  # noqa: E402


def activate(app):
    win = Gtk.ApplicationWindow(application=app, title="clipppy paste target")
    entry = Gtk.Entry()
    entry.connect("changed", lambda e: print(json.dumps({"event": "pasted", "text": e.get_text()}), flush=True))
    win.set_child(entry)
    win.connect("map", lambda *_: print(json.dumps({"event": "mapped"}), flush=True))
    win.present()
    entry.grab_focus()


app = Gtk.Application(application_id="io.github.shahparshva72.ClipppySpikePaste",
                      flags=Gio.ApplicationFlags.NON_UNIQUE)
app.connect("activate", activate)
app.run(None)
