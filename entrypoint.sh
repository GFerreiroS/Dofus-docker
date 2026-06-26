#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_PASSWORD="${VNC_PASSWORD:-}"
VNC_PORT="${VNC_PORT:-8080}"
AUDIO_PORT="${AUDIO_PORT:-3000}"
AUDIO_WS_PORT="${AUDIO_WS_PORT:-3001}"
AUDIO_SAMPLE_RATE="${AUDIO_SAMPLE_RATE:-44100}"
AUDIO_BITRATE="${AUDIO_BITRATE:-128k}"
KASM_INTERNAL_PORT="${KASM_INTERNAL_PORT:-8081}"
RFB_PORT="${RFB_PORT:-$((5900 + DISPLAY_NUM))}"
VNC_BACKEND="${VNC_BACKEND:-tigervnc}"
USER_ID="${USER_ID:-1000}"
GROUP_ID="${GROUP_ID:-1000}"

# Export for Supervisor's %(ENV_*)s expansion
export DISPLAY_NUM RESOLUTION VNC_PORT VNC_PASSWORD AUDIO_PORT AUDIO_WS_PORT ENABLE_GPU
export AUDIO_SAMPLE_RATE AUDIO_BITRATE
export KASM_INTERNAL_PORT RFB_PORT VNC_BACKEND
export USER_ID GROUP_ID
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
    chown -R dofus:dofus /opt/ankama-launcher-extracted /opt/backends /opt/monitor /home/dofus/.vnc 2>/dev/null || true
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

# ── Enable/disable VNC server and gateway services based on backend ──
if [ "${VNC_BACKEND}" == "kasmvnc" ]; then
    echo "[entrypoint] Legacy KasmVNC backend selected"
    sed -i 's/^autostart=true/autostart=false/' /etc/supervisor/conf.d/tigervnc.conf
    sed -i 's/^autostart=false/autostart=true/' /etc/supervisor/conf.d/kasmvnc.conf
    sed -i 's/^autostart=true/autostart=false/' /etc/supervisor/conf.d/vnc-gateway.conf
    sed -i 's/^autostart=true/autostart=false/' /etc/supervisor/conf.d/audio-ws.conf
else
    # Default: Xorg dummy + x11vnc + noVNC + native audio (GPU/Vulkan support)
    echo "[entrypoint] Xorg + x11vnc + noVNC backend selected; activating xorg + x11vnc + vnc-gateway + audio-ws"
    # Disable TigerVNC and KasmVNC
    sed -i 's/^autostart=true/autostart=false/' /etc/supervisor/conf.d/tigervnc.conf
    sed -i 's/^autostart=true/autostart=false/' /etc/supervisor/conf.d/kasmvnc.conf
    # Enable Xorg + x11vnc + gateway + audio
    sed -i 's/^autostart=false/autostart=true/' /etc/supervisor/conf.d/xorg.conf
    sed -i 's/^autostart=false/autostart=true/' /etc/supervisor/conf.d/x11vnc.conf
    sed -i 's/^autostart=false/autostart=true/' /etc/supervisor/conf.d/vnc-gateway.conf
    sed -i 's/^autostart=false/autostart=true/' /etc/supervisor/conf.d/audio-ws.conf
    sed -i 's/^autostart=false/autostart=true/' /etc/supervisor/conf.d/openbox.conf
    # Start openbox on :0 after Xorg is ready
    if [ -c /dev/dri/renderD128 ]; then
        echo "[entrypoint] GPU detected — Vulkan/DRI3 enabled via Xorg dummy + DRI3"
    fi
fi

# Launcher is now on-demand (autostart=false), no config changes needed

# ── Ensure supervisor log directory exists ───────────────────────────
mkdir -p /var/log/supervisor

# ── Launch Supervisor in foreground ──────────────────────────────────
echo "[entrypoint] Starting Supervisor..."
exec supervisord -n -c /etc/supervisor/supervisord.conf
