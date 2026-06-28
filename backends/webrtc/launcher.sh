#!/bin/bash
# Ankama Launcher under cage's XWayland. NO VirtualGL — the game (Dofus.x64,
# a child of the launcher) renders natively on the GPU via XWayland/Mesa, which is
# the whole point of this backend. DISPLAY is provided by cage.
set -e

USER_ID="${USER_ID:-1000}"
export HOME=/home/dofus
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"

# Route game audio into the capture sink (created by audio.sh); the streamer
# captures dofus_null.monitor. Harmless if no Pulse server is running.
export PULSE_SERVER="${PULSE_SERVER:-unix:${XDG_RUNTIME_DIR}/pulse/native}"
export PULSE_SINK="${PULSE_SINK:-dofus_null}"

# Force the launcher onto X11/XWayland. cage exports WAYLAND_DISPLAY to its
# children, so Electron (Ozone) would otherwise try to talk Wayland to cage's
# compositor and crash the connection (cage then dies "failed to read Wayland
# events: Broken pipe", coredump). Unset it + pin the GTK/Ozone backends to X11 so
# the launcher uses cage's XWayland DISPLAY only. glxgears (pure X11) never hit
# this; the Electron launcher does.
unset WAYLAND_DISPLAY
export GDK_BACKEND=x11
export OZONE_PLATFORM=x11

# Wait for cage's XWayland DISPLAY to come up.
echo "[launcher] waiting for XWayland DISPLAY=${DISPLAY:-(unset)}..."
for _ in $(seq 1 120); do
    [ -n "$DISPLAY" ] && xdpyinfo >/dev/null 2>&1 && break
    sleep 0.5
done

# Browser for the launcher's OAuth/2FA login (xdg-open honours $BROWSER).
export BROWSER=/usr/local/bin/chromium
mkdir -p /home/dofus/.config
cat > /home/dofus/.config/mimeapps.list <<'EOF'
[Default Applications]
x-scheme-handler/http=chromium.desktop
x-scheme-handler/https=chromium.desktop
EOF

# Per-session DBus.
eval "$(dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS

# Clear a stale Chromium singleton lock (keyed to the old container hostname).
rm -f /home/dofus/.config/chromium/Singleton* 2>/dev/null || true

echo "[launcher] starting Ankama Launcher (native GPU render via XWayland, no VGL)"
exec /opt/ankama-launcher-extracted/zaap \
    --no-sandbox \
    --disable-setuid-sandbox \
    --disable-dev-shm-usage \
    --disable-gpu \
    --ozone-platform=x11
