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
ENABLE_GPU="${ENABLE_GPU:-auto}"
VGL_FPS="${VGL_FPS:-60}"
USER_ID="${USER_ID:-1000}"
GROUP_ID="${GROUP_ID:-1000}"

# Export for Supervisor's %(ENV_*)s expansion
export DISPLAY_NUM RESOLUTION VNC_PORT VNC_PASSWORD AUDIO_PORT AUDIO_WS_PORT ENABLE_GPU
export AUDIO_SAMPLE_RATE AUDIO_BITRATE
export KASM_INTERNAL_PORT RFB_PORT VNC_BACKEND
export USER_ID GROUP_ID VGL_FPS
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

# ── Clear stale Chromium profile lock from a previous container ───────
# The Singleton{Lock,Socket,Cookie} files are keyed to the container hostname,
# which changes on every run, so a lock left in the persisted volume always
# looks "in use by another computer" and blocks Chromium. No Chromium is
# running yet at this point, so removing them is safe.
rm -f /home/dofus/.config/chromium/Singleton* 2>/dev/null || true

# ── Runtime password override ────────────────────────────────────────
if [ -n "${VNC_PASSWORD}" ]; then
    echo "[entrypoint] Setting VNC password from VNC_PASSWORD env var"
    su - dofus -c "/opt/scripts/kasmvnc-setpasswd.sh '${VNC_PASSWORD}'"
fi

# ── Enable/disable VNC server and gateway services based on backend ──
# Deterministically set autostart for every program; only the ones a backend
# needs are turned on. (audio-http, monitor, dbus are governed by their own
# confs and stay as configured.)
set_autostart() {  # $1=program, $2=true|false
    sed -i "s/^autostart=.*/autostart=$2/" "/etc/supervisor/conf.d/$1.conf"
}

case "${VNC_BACKEND}" in
    kasmvnc)
        echo "[entrypoint] Legacy KasmVNC backend (serves its own web UI on VNC_PORT)"
        set_autostart kasmvnc true
        set_autostart tigervnc false
        set_autostart xorg false
        set_autostart x11vnc false
        set_autostart openbox false
        set_autostart vnc-gateway false
        set_autostart audio-ws false
        set_autostart sunshine false
        ;;
    x11vnc|native|xorg)
        echo "[entrypoint] Experimental Xorg-dummy + x11vnc backend + gateway + native audio"
        set_autostart kasmvnc false
        set_autostart tigervnc false
        set_autostart xorg true
        set_autostart x11vnc true
        set_autostart openbox true
        set_autostart vnc-gateway true
        set_autostart audio-ws true
        set_autostart sunshine false
        ;;
    sunshine|moonlight)
        # GPU-encoded (VA-API) streaming for Moonlight clients. Reuses the
        # shared Xorg-dummy + openbox + launcher (game via VirtualGL); Sunshine
        # captures that display and handles its own audio, so the VNC gateway
        # and audio servers are not needed.
        echo "[entrypoint] Sunshine backend (GPU-encoded; connect with a Moonlight client)"
        set_autostart kasmvnc false
        set_autostart tigervnc false
        set_autostart xorg true
        set_autostart x11vnc false
        set_autostart openbox true
        set_autostart vnc-gateway false
        set_autostart audio-ws false
        set_autostart audio-http false
        set_autostart sunshine true
        ;;
    tigervnc|*)
        # Default. TigerVNC starts its own Xvnc + openbox-session; the game is
        # GPU-accelerated separately via VirtualGL (Dofus is OpenGL).
        echo "[entrypoint] TigerVNC backend + gateway + native audio (GPU via VirtualGL)"
        set_autostart kasmvnc false
        set_autostart tigervnc true
        set_autostart xorg false
        set_autostart x11vnc false
        set_autostart openbox false
        set_autostart vnc-gateway true
        set_autostart audio-ws true
        set_autostart sunshine false
        ;;
esac

if [ "${ENABLE_GPU}" != "false" ] && [ "${ENABLE_GPU}" != "none" ] && [ -c /dev/dri/renderD128 ]; then
    echo "[entrypoint] GPU render node present — game will run under VirtualGL (vglrun -d egl0)"
fi

# Launcher is now on-demand (autostart=false), no config changes needed

# ── Ensure supervisor log directory exists ───────────────────────────
mkdir -p /var/log/supervisor

# ── Launch Supervisor in foreground ──────────────────────────────────
echo "[entrypoint] Starting Supervisor..."
exec supervisord -n -c /etc/supervisor/supervisord.conf
