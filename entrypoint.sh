#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-1}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_PASSWORD="${VNC_PASSWORD:-}"
VNC_PORT="${VNC_PORT:-8080}"
AUDIO_PORT="${AUDIO_PORT:-3000}"
USER_ID="${USER_ID:-1000}"
GROUP_ID="${GROUP_ID:-1000}"

# Export for Supervisor's %(ENV_*)s expansion
export DISPLAY_NUM RESOLUTION VNC_PORT VNC_PASSWORD AUDIO_PORT ENABLE_GPU
export NVIDIA_VISIBLE_DEVICES NVIDIA_DRIVER_CAPABILITIES
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"

echo "[entrypoint] Resolution: ${RESOLUTION}"
echo "[entrypoint] Display:    :${DISPLAY_NUM}"
echo "[entrypoint] VNC port:   ${VNC_PORT}"

# ── Map container user to host UID/GID if requested ──────────────────
if [ "$USER_ID" != "1000" ] || [ "$GROUP_ID" != "1000" ]; then
    echo "[entrypoint] Mapping dofus user to UID=${USER_ID} GID=${GROUP_ID}"
    groupmod -g "$GROUP_ID" dofus 2>/dev/null || true
    usermod -u "$USER_ID" -g "$GROUP_ID" dofus 2>/dev/null || true
    # Ajustar propiedad de recursos que el usuario dofus necesita leer/ejecutar
    chown -R dofus:dofus /opt/ankama-launcher-extracted /opt/audio /opt/monitor /home/dofus/.vnc 2>/dev/null || true
fi

# ── Ensure runtime directories exist (tmpfs resets /run at container start) ─
mkdir -p /run/user/${USER_ID} /home/dofus/.config/pulse
chown -R dofus:dofus /run/user/${USER_ID} /home/dofus/.config
chmod 700 /run/user/${USER_ID}

# ── Ensure home directory ownership (relevant when a volume is mounted) ─
chown -R dofus:dofus /home/dofus

# ── Runtime password override ────────────────────────────────────────
if [ -n "${VNC_PASSWORD}" ]; then
    echo "[entrypoint] Setting VNC password from VNC_PASSWORD env var"
    su - dofus -c "/opt/scripts/kasmvnc-setpasswd.sh '${VNC_PASSWORD}'"
fi

# ── Ensure supervisor log directory exists ───────────────────────────
mkdir -p /var/log/supervisor

# ── Launch Supervisor in foreground ──────────────────────────────────
echo "[entrypoint] Starting Supervisor..."
exec supervisord -n -c /etc/supervisor/supervisord.conf
