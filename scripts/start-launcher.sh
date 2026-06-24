#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
VNC_PORT="${VNC_PORT:-8080}"
VNC_PASSWORD="${VNC_PASSWORD:-dofus123}"
USER_ID="${USER_ID:-1000}"

echo "[launcher] Setting up environment..."
export DISPLAY=":${DISPLAY_NUM}"
export HOME=/home/dofus
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"
export PULSE_SINK=dofus_null

# ── Wait for the VNC gateway to be ready ─────────────────────────────
echo "[launcher] Waiting for VNC gateway on port ${VNC_PORT}..."
for i in $(seq 1 60); do
    if curl -s -o /dev/null "http://127.0.0.1:${VNC_PORT}/" 2>/dev/null; then
        echo "[launcher] VNC gateway is ready"
        break
    fi
    sleep 1
done

# ── Start a DBus session bus and export its address ──────────────────
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    eval "$(dbus-launch --sh-syntax --exit-with-session)"
    export DBUS_SESSION_BUS_ADDRESS
    echo "[launcher] DBus session bus: ${DBUS_SESSION_BUS_ADDRESS}"
fi

# ── Ensure required directories exist ────────────────────────────────
mkdir -p /home/dofus/.config /home/dofus/.local/share /home/dofus/.cache

# ── Configurar navegador por defecto para logins OAuth/2FA/captcha ───
# /usr/local/bin/chromium is a wrapper that disables the sandbox, which is
# required when running inside Docker.
if [ -x /usr/local/bin/chromium ]; then
    export BROWSER=/usr/local/bin/chromium
    mkdir -p /home/dofus/.config
    cat > /home/dofus/.config/mimeapps.list <<EOF
[Default Applications]
x-scheme-handler/http=chromium.desktop
x-scheme-handler/https=chromium.desktop
x-scheme-handler/about=chromium.desktop
EOF
fi

# ── Launch Ankama Launcher (extracted AppImage) ──────────────────────
LAUNCHER_DIR="/opt/ankama-launcher-extracted"
LAUNCHER="${LAUNCHER_DIR}/AppRun"
if [ ! -x "${LAUNCHER}" ]; then
    echo "[launcher] ERROR: ${LAUNCHER} not found or not executable" >&2
    exit 1
fi

# AppRun needs APPDIR set when invoked outside of the AppImage runtime
export APPDIR="${LAUNCHER_DIR}"

echo "[launcher] Starting Ankama Launcher..."

# The Ankama Launcher (Electron app) runs with --disable-gpu to avoid
# the GLES library loading issues in the sandboxed GPU process.
# Use --single-process to prevent forking which causes supervisor to think the process died.
# GPU acceleration for the actual game (Dofus) will be handled separately
# by wrapping the game executable with vglrun -d egl0.
exec python3 /opt/scripts/wrap-launcher.py "${LAUNCHER}" \
    --no-sandbox \
    --disable-setuid-sandbox \
    --disable-dev-shm-usage \
    --disable-gpu \
    --single-process
