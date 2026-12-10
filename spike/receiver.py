#!/usr/bin/env python3
"""Phase 0 spike receiver: stands in for the Clipppy app on D-Bus.

Logs every PushItem/Toggle call as one JSON line on stdout.
"""
import hashlib
import json
import time

from gi.repository import Gio, GLib

NAME = "io.github.shahparshva72.Clipppy"
PATH = "/io/github/shahparshva72/Clipppy"
XML = """
<node>
  <interface name="io.github.shahparshva72.Clipppy">
    <method name="PushItem">
      <arg type="s" direction="in" name="backend"/>
      <arg type="as" direction="in" name="mimes"/>
      <arg type="s" direction="in" name="mime"/>
      <arg type="ay" direction="in" name="data"/>
      <arg type="s" direction="in" name="source_app"/>
    </method>
    <method name="Toggle"/>
  </interface>
</node>
"""


def log(event, **fields):
    print(json.dumps({"t": round(time.time(), 3), "event": event, **fields}), flush=True)


def on_call(conn, sender, path, iface, method, params, invocation):
    if method == "PushItem":
        backend, mimes, mime, data, source = params.unpack()
        data = bytes(data)
        preview = data[:80].decode("utf-8", "replace") if mime.startswith(("text", "UTF8")) else None
        log("push", backend=backend, mime=mime, size=len(data), source=source,
            sha256=hashlib.sha256(data).hexdigest()[:12], preview=preview, mimes=mimes)
    elif method == "Toggle":
        log("toggle")
    invocation.return_value(None)


def on_bus(conn, _name):
    node = Gio.DBusNodeInfo.new_for_xml(XML)
    conn.register_object(PATH, node.interfaces[0], on_call, None, None)
    log("bus-acquired", name=NAME)


if __name__ == "__main__":
    Gio.bus_own_name(Gio.BusType.SESSION, NAME, Gio.BusNameOwnerFlags.NONE,
                     on_bus, None, lambda *_: log("name-lost"))
    GLib.MainLoop().run()
