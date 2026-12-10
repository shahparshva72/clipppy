#!/usr/bin/env bash
# Run the headless spike tests against another Fedora release's GNOME Shell.
#   ./test-in-container.sh 41
set -euo pipefail
VER="${1:?fedora version, e.g. 41}"
HERE="$(cd "$(dirname "$0")" && pwd)"
IMG="clipppy-spike-f$VER"
if ! podman image exists "$IMG"; then
  podman build -t "$IMG" -f - "$HERE" <<DOCKERFILE
FROM registry.fedoraproject.org/fedora:$VER
RUN dnf -y install --setopt=install_weak_deps=False gnome-shell mesa-dri-drivers \
      wl-clipboard python3-gobject gtk4 dbus-daemon dbus-tools glib2 hicolor-icon-theme \
      procps-ng findutils && dnf clean all
DOCKERFILE
fi
# Container fixes for a bare GNOME Shell (none of these matter on a real desktop):
#  - a system D-Bus: GNOME 47 reads keyboard layouts from localed on the system bus
#  - no /run/systemd/seats: otherwise the shell assumes logind is running and crashes
#  - /tmp/.X11-unix: GNOME 47 starts Xwayland at launch
podman run --rm -v "$HERE:/spike:ro,z" -e XDG_RUNTIME_DIR=/tmp/run "$IMG" bash -c '
  rm -rf /run/systemd/seats; mkdir -p /run/dbus; dbus-daemon --system --fork
  mkdir -m 700 -p /tmp/run; mkdir -m 1777 -p /tmp/.X11-unix
  gnome-shell --version
  /spike/run-headless.sh /tmp/out 2>/dev/null; rc=$?
  echo "--- extension log lines"; grep -E "\[clipppy-spike\] (enabled|skipped)|JS ERROR" /tmp/out/shell.log | head -20
  exit $rc'
