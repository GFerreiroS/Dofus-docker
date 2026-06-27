#!/bin/bash
# Wrapper to launch Ankama Launcher with proper DBus session

set -e

# Ensure XDG_RUNTIME_DIR exists and has correct ownership
USER_ID="${USER_ID:-$(id -u)}"
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"
mkdir -p "/run/user/${USER_ID}"
chown "$(id -u)":"$(id -g)" "/run/user/${USER_ID}" 2>/dev/null || true

# Route the game's audio into the dofus_null sink for ALL backends:
#  - VNC backends: the ws/http audio servers capture dofus_null.monitor.
#  - sunshine: `audio_sink = dofus_null` makes Sunshine's recorder capture
#    dofus_null.monitor too (verified live: the "sunshine-record" source-output
#    reads dofus_null.monitor). Sunshine ALSO creates sink-sunshine-stereo and
#    makes it the *default* sink, but it does NOT record that — so the game must
#    stay pinned to dofus_null or its audio lands on the wrong (uncaptured) sink.
export PULSE_SINK=dofus_null

# ── Wait for the X display to be ready ───────────────────────────────
# When started automatically by supervisor at boot, the VNC server (Xvnc /
# Xorg) may not be up yet. Wait for its socket so zaap doesn't fail on a
# missing DISPLAY and crash-loop.
export DISPLAY="${DISPLAY:-:${DISPLAY_NUM:-1}}"
DISP_NUM="${DISPLAY#:}"
DISP_NUM="${DISP_NUM%%.*}"
echo "[launcher] Waiting for X display :${DISP_NUM}..."
for _ in $(seq 1 120); do
    if [ -S "/tmp/.X11-unix/X${DISP_NUM}" ]; then
        echo "[launcher] X display :${DISP_NUM} is ready"
        break
    fi
    sleep 0.5
done

# Start DBus session bus
eval "$(dbus-launch --sh-syntax --exit-with-session)"
export DBUS_SESSION_BUS_ADDRESS

# ── Default browser for the launcher's login (OAuth / 2FA / captcha) ──
# zaap opens external login URLs via xdg-open. Under openbox (no desktop
# environment) xdg-open honors $BROWSER; the mimeapps.list maps http(s) to the
# Chromium .desktop entry as a fallback. /usr/local/bin/chromium is the
# no-sandbox wrapper required inside Docker.
if [ -x /usr/local/bin/chromium ]; then
    export BROWSER=/usr/local/bin/chromium
    mkdir -p /home/dofus/.config
    cat > /home/dofus/.config/mimeapps.list <<'EOF'
[Default Applications]
x-scheme-handler/http=chromium.desktop
x-scheme-handler/https=chromium.desktop
x-scheme-handler/about=chromium.desktop
x-scheme-handler/unknown=chromium.desktop
EOF
fi

# ── GPU acceleration via VirtualGL ───────────────────────────────────
# Dofus (Unity) renders with OpenGL on Linux, so VirtualGL is the right tool:
# it interposes the game's GL calls and renders them on the GPU via the EGL
# device (/dev/dri/renderD128), independent of the (software) Xvnc display.
# The launcher (Electron) runs with --disable-gpu, so VGL is a no-op for it;
# the Dofus.x64 child process inherits VGL's interposer and gets the GPU.
ENABLE_GPU="${ENABLE_GPU:-auto}"

# Runtime game FPS cap override, set from the web UI via the gateway. Takes
# precedence over the VGL_FPS env so the user's choice survives restarts.
FPS_FILE="/home/dofus/.vnc/vgl_fps"
if [ -f "$FPS_FILE" ]; then
    _fps="$(tr -d '[:space:]' < "$FPS_FILE" 2>/dev/null)"
    if printf '%s' "$_fps" | grep -Eq '^[0-9]+$'; then
        VGL_FPS="$_fps"
    fi
fi

VGL_PREFIX=()
if [ "${ENABLE_GPU}" != "false" ] && [ "${ENABLE_GPU}" != "none" ] \
        && [ -c /dev/dri/renderD128 ] && command -v vglrun >/dev/null 2>&1; then
    # Cap VirtualGL's frame delivery to a steady 60 fps. Without this, frame
    # spoiling delivers the GPU's uncapped output, which makes the rate jump
    # around; capping it smooths the displayed framerate and cuts readback load.
    export VGL_FPS="${VGL_FPS:-60}"
    echo "[launcher] GPU detected — launching under VirtualGL (vglrun -d egl0, VGL_FPS=${VGL_FPS})"
    VGL_PREFIX=(vglrun -d egl0)
else
    echo "[launcher] No usable GPU (ENABLE_GPU=${ENABLE_GPU}) — software rendering (llvmpipe)"
fi

# Launch Ankama Launcher.
# NOTE: do NOT use --single-process. Chromium's single-process mode is
# unmaintained and crashes the launcher right after the main window opens
# ("Exited too quickly" -> supervisor FATAL). Normal multi-process Electron
# keeps the main process in the foreground, which supervisor tracks correctly.
LAUNCH=( "${VGL_PREFIX[@]}" /opt/ankama-launcher-extracted/zaap \
    --no-sandbox \
    --disable-setuid-sandbox \
    --disable-dev-shm-usage \
    --disable-gpu )

# ── Multi-instance: isolate the launcher's network namespace (opt-in) ──────
# The Ankama launcher's Zaap IPC server binds HARDCODED 127.0.0.1:26116/26117
# (proven: ZAAP_PORT only moves the game's --port, not the server). With the
# sunshine backend we run the container in network_mode: host (required so udev
# delivers Moonlight's virtual-input hot-plug events to Xorg). That puts every
# instance's launcher — and any launcher running natively on the host — in the
# SAME host loopback, so they collide on 26116/26117 (EADDRINUSE → the in-game
# "can't connect to the launcher" error).
#
# Fix: run ONLY the launcher (+ its child game) in a private network namespace
# via `pasta` (passt), which also NATs its outbound traffic so login/patching
# still work. localhost is then per-instance, so 26116/26117 never collide.
# Sunshine stays in the container's host netns (input hot-plug unaffected), and
# X11/PulseAudio reach the game over their /tmp & /run UNIX sockets, which cross
# the netns boundary unchanged. The game's input still arrives via X (XTEST/evdev
# through Xorg), not the network, so isolating the launcher's net is transparent.
#
# Opt-in via ZAAP_ISOLATE=1 (set by setup.sh for multi-instance sunshine). If
# pasta or /dev/net/tun is missing, fall back to the normal launch — never break
# the single-instance path or any VNC backend.
if [ "${VNC_BACKEND:-tigervnc}" = sunshine ] && [ "${ZAAP_ISOLATE:-0}" = 1 ]; then
    # Preflight: actually run pasta once (exec `true`) so we only commit to it if
    # it can create the netns here (it needs /dev/net/tun + the right caps/userns
    # for the non-root `dofus` user). If anything is missing, fall through to the
    # normal launch instead of exec'ing a doomed pasta (which would FATAL the
    # launcher under supervisor).
    if command -v pasta >/dev/null 2>&1 && [ -c /dev/net/tun ] \
            && pasta --config-net -- true >/dev/null 2>&1; then
        echo "[launcher] ZAAP_ISOLATE=1 — launching in a private netns (pasta) so Zaap IPC 26116/26117 is per-instance"
        exec pasta --config-net -- "${LAUNCH[@]}"
    else
        echo "[launcher] WARN: ZAAP_ISOLATE=1 but pasta preflight failed (need passt + /dev/net/tun + caps) — launching WITHOUT netns isolation (single-instance only)"
    fi
fi

exec "${LAUNCH[@]}"