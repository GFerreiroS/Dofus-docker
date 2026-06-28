#!/bin/bash
# Entrypoint for the GPU-native WebRTC backend image (separate from the debian:12
# image). Sets up the runtime dir + env, then hands off to supervisor which runs:
#   streamer (waylanddisplaysrc → … → sink, creates the Wayland socket)
#   session  (waits for the socket, runs gamescope + the app under XWayland)
set -e

USER_ID="${USER_ID:-1000}"
GROUP_ID="${GROUP_ID:-1000}"

# Map the dofus user to the host UID/GID if requested (matches the debian image).
if [ "$USER_ID" != "1000" ] || [ "$GROUP_ID" != "1000" ]; then
    groupmod -g "$GROUP_ID" dofus 2>/dev/null || true
    usermod -u "$USER_ID" -g "$GROUP_ID" dofus 2>/dev/null || true
fi

export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
mkdir -p "$XDG_RUNTIME_DIR"
chown "$USER_ID:$GROUP_ID" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
chown -R "$USER_ID:$GROUP_ID" /home/dofus 2>/dev/null || true

# Defaults (overridable via -e). Exported so supervisor %(ENV_*)s can read them.
export RESOLUTION="${RESOLUTION:-1920x1080}"
export FRAMERATE="${FRAMERATE:-60}"
export VNC_PORT="${VNC_PORT:-8080}"            # browser web client (HTTP)
export SIGNAL_PORT="${SIGNAL_PORT:-8443}"      # webrtcsink signalling WebSocket
export VNC_PASSWORD="${VNC_PASSWORD:-dofus123}"
export RENDER_NODE="${RENDER_NODE:-/dev/dri/renderD128}"
export WEBRTC_BITRATE="${WEBRTC_BITRATE:-20000}"   # kbps target
export WEBRTC_ENCODER="${WEBRTC_ENCODER:-vah264enc}"
export XWAYLAND_DISPLAY_NUM="${XWAYLAND_DISPLAY_NUM:-71}"   # session X display; clipboard paste targets it
export USER_ID GROUP_ID
# Optional foundation test app instead of the Ankama launcher (e.g. vkcube/glxgears).
export WEBRTC_TEST_APP="${WEBRTC_TEST_APP:-}"

echo "[webrtc] resolution=${RESOLUTION} fps=${FRAMERATE} render_node=${RENDER_NODE} web=${VNC_PORT} signal=${SIGNAL_PORT}"
echo "[webrtc] render node present: $([ -e "${RENDER_NODE}" ] && echo yes || echo NO)"

mkdir -p /var/log/supervisor
exec supervisord -n -c /etc/supervisor/supervisord.conf
