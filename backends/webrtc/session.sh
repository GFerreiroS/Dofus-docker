#!/bin/bash
# Runs the X11 app stack as a client of the streamer's headless Smithay compositor.
#
# We deliberately use **Xwayland in ROOTFUL mode** (one X screen presented as a
# SINGLE Wayland surface) rather than cage: cage segfaults running the Electron
# Ankama launcher (it handles simple X apps like glxgears fine, but dies on the
# launcher's windows -> "failed to read Wayland events: Broken pipe" + coredump).
# Xwayland-rootful is the proven debian model (Xorg-dummy + openbox + launcher),
# adapted to Wayland: smithay captures the single Xwayland surface; openbox manages
# windows inside; the launcher + Dofus render via XWayland on the GPU. Input flows
# browser -> webrtcsink data channel -> GstNavigation -> smithay -> Xwayland -> app.
set -e

USER_ID="${USER_ID:-1000}"
export HOME=/home/dofus
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"

RES="${RESOLUTION:-1920x1080}"; W="${RES%x*}"; H="${RES#*x}"
# High display number to avoid colliding with the host's X server: under
# network_mode: host the X11 ABSTRACT sockets (@/tmp/.X11-unix/Xn) are shared with
# the host, so :0/:1 may already be taken by the desktop.
XNUM="${XWAYLAND_DISPLAY_NUM:-71}"
XDISPLAY=":${XNUM}"

# Find the LIVE compositor socket (there can be a stale wayland-0 from an earlier
# streamer restart whose file exists but refuses connections -> probe, don't guess).
echo "[session] waiting for a live compositor Wayland socket in ${XDG_RUNTIME_DIR}..."
accepts() {
    python3 - "$1" <<'PY' 2>/dev/null
import socket, sys
s = socket.socket(socket.AF_UNIX)
try:
    s.connect(sys.argv[1]); sys.exit(0)
except OSError:
    sys.exit(1)
PY
}
SOCK=""
for _ in $(seq 1 120); do
    for cand in "$XDG_RUNTIME_DIR"/wayland-*; do
        case "$cand" in *.lock) continue;; esac
        [ -S "$cand" ] || continue
        if accepts "$cand"; then SOCK="$(basename "$cand")"; break; fi
    done
    [ -n "$SOCK" ] && break
    sleep 0.5
done
[ -n "$SOCK" ] || { echo "[session] FATAL: no live Wayland socket appeared"; exit 1; }
export WAYLAND_DISPLAY="$SOCK"
echo "[session] compositor=${WAYLAND_DISPLAY}, X display=${XDISPLAY} (${W}x${H})"

# Clean up children on exit so supervisor restarts cleanly (no orphaned Xwayland).
cleanup() { kill "$APPPID" "$WMPID" "$XWPID" 2>/dev/null; }
trap cleanup EXIT

# Stale X socket for our display number (left by a previous run) blocks the bind.
rm -f "/tmp/.X11-unix/X${XNUM}" 2>/dev/null || true

# Xwayland rootful: the whole X screen becomes one fullscreen Wayland surface that
# the streamer's smithay compositor captures.
Xwayland "${XDISPLAY}" -fullscreen -geometry "${W}x${H}" -host-grab &
XWPID=$!
export DISPLAY="${XDISPLAY}"

echo "[session] waiting for XWayland ${XDISPLAY} to come up..."
for _ in $(seq 1 60); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.5; done
xdpyinfo >/dev/null 2>&1 || { echo "[session] FATAL: XWayland did not start"; exit 1; }

# Lightweight WM for proper window placement/fullscreen (matches the debian model).
openbox &
WMPID=$!
sleep 0.5

# Launch the app (the Ankama launcher, or $WEBRTC_TEST_APP for foundation testing).
APP="${WEBRTC_TEST_APP:-/opt/webrtc/launcher.sh}"
echo "[session] launching ${APP} on ${DISPLAY}"
"${APP}" &
APPPID=$!

# Tie this program's lifetime to Xwayland; if it dies, exit so supervisor restarts.
wait "$XWPID"
echo "[session] Xwayland exited"
