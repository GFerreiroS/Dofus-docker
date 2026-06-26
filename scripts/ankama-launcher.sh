#!/bin/bash
# Wrapper to launch Ankama Launcher with proper DBus session

set -e

# Ensure XDG_RUNTIME_DIR exists and has correct ownership
USER_ID="${USER_ID:-$(id -u)}"
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"
mkdir -p "/run/user/${USER_ID}"
chown "$(id -u)":"$(id -g)" "/run/user/${USER_ID}" 2>/dev/null || true

# Route the game's audio to the virtual sink captured by the audio server
export PULSE_SINK=dofus_null

# Start DBus session bus
eval "$(dbus-launch --sh-syntax --exit-with-session)"
export DBUS_SESSION_BUS_ADDRESS

# ── GPU acceleration via VirtualGL ───────────────────────────────────
# Dofus (Unity) renders with OpenGL on Linux, so VirtualGL is the right tool:
# it interposes the game's GL calls and renders them on the GPU via the EGL
# device (/dev/dri/renderD128), independent of the (software) Xvnc display.
# The launcher (Electron) runs with --disable-gpu, so VGL is a no-op for it;
# the Dofus.x64 child process inherits VGL's interposer and gets the GPU.
ENABLE_GPU="${ENABLE_GPU:-auto}"
VGL_PREFIX=()
if [ "${ENABLE_GPU}" != "false" ] && [ "${ENABLE_GPU}" != "none" ] \
        && [ -c /dev/dri/renderD128 ] && command -v vglrun >/dev/null 2>&1; then
    echo "[launcher] GPU detected — launching under VirtualGL (vglrun -d egl0)"
    VGL_PREFIX=(vglrun -d egl0)
else
    echo "[launcher] No usable GPU (ENABLE_GPU=${ENABLE_GPU}) — software rendering (llvmpipe)"
fi

# Launch Ankama Launcher
exec "${VGL_PREFIX[@]}" /opt/ankama-launcher-extracted/zaap \
    --no-sandbox \
    --disable-setuid-sandbox \
    --disable-dev-shm-usage \
    --disable-gpu \
    --single-process