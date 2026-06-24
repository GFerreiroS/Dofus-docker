#!/bin/bash
# VNC backend controller for the Dofus container.
# Implements the common backend interface: start, stop, healthcheck, config.
#
# Usage:
#   backend.sh start   -> launch KasmVNC + native audio
#   backend.sh stop    -> stop KasmVNC + native audio
#   backend.sh health  -> exit 0 if the VNC web endpoint is reachable
#   backend.sh config  -> print backend configuration as JSON

set -e

DISPLAY_NUM="${DISPLAY_NUM:-1}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_PORT="${VNC_PORT:-8080}"
VNC_PASSWORD="${VNC_PASSWORD:-dofus123}"
ENABLE_GPU="${ENABLE_GPU:-auto}"
AUDIO_PORT="${AUDIO_PORT:-3000}"
AUDIO_WS_PORT="${AUDIO_WS_PORT:-3001}"
VNC_BACKEND="${VNC_BACKEND:-kasmvnc}"

BACKEND_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Internal ports used when the gateway is enabled.
KASM_INTERNAL_PORT="${KASM_INTERNAL_PORT:-8081}"

start() {
    echo "[vnc-backend] Starting VNC backend (${VNC_BACKEND})..."

    case "${VNC_BACKEND}" in
        kasmvnc)
            # Legacy mode: KasmVNC serves its own web UI on VNC_PORT.
            exec "${BACKEND_DIR}/kasmvnc/start.sh"
            ;;
        novnc|native|gateway)
            # Native audio mode: KasmVNC on internal port, gateway on VNC_PORT.
            export KASM_WEBSOCKET_PORT="${KASM_INTERNAL_PORT}"
            # Launch gateway in foreground; it is responsible for keeping the backend alive.
            exec "${BACKEND_DIR}/gateway/gateway.py"
            ;;
        *)
            echo "[vnc-backend] ERROR: Unknown VNC_BACKEND=${VNC_BACKEND}" >&2
            exit 1
            ;;
    esac
}

stop() {
    echo "[vnc-backend] Stopping VNC backend..."
    pkill -f "kasmvncserver" || true
    pkill -f "websocket_audio.py" || true
    pkill -f "gateway.py" || true
}

health() {
    local port="${VNC_PORT}"
    if curl -s -o /dev/null -u "dofus:${VNC_PASSWORD}" "http://127.0.0.1:${port}/" 2>/dev/null; then
        echo "{"\"ok\"":true,"\"backend\"":"\"${VNC_BACKEND}\""}"
        return 0
    fi
    echo "{"\"ok\"":false,"\"backend\"":"\"${VNC_BACKEND}\""}"
    return 1
}

config() {
    cat <<EOF
{
  "backend": "vnc",
  "variant": "${VNC_BACKEND}",
  "display": "${DISPLAY_NUM}",
  "resolution": "${RESOLUTION}",
  "vnc_port": "${VNC_PORT}",
  "audio_port": "${AUDIO_PORT}",
  "audio_ws_port": "${AUDIO_WS_PORT}",
  "kasm_internal_port": "${KASM_INTERNAL_PORT}"
}
EOF
}

case "${1:-}" in
    start) start ;;
    stop) stop ;;
    health) health ;;
    config) config ;;
    *)
        echo "Usage: $0 {start|stop|health|config}" >&2
        exit 1
        ;;
esac
