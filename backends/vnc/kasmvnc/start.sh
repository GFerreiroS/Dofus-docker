#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-1}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_PORT="${VNC_PORT:-8080}"
ENABLE_GPU="${ENABLE_GPU:-auto}"
VNC_BACKEND="${VNC_BACKEND:-kasmvnc}"
KASM_INTERNAL_PORT="${KASM_INTERNAL_PORT:-8081}"

echo "[kasmvnc] Cleaning up stale lock files for display :${DISPLAY_NUM}..."
rm -f "/tmp/.X${DISPLAY_NUM}-lock"
rm -f "/tmp/.X11-unix/X${DISPLAY_NUM}"

# ── Detect GPU and build extra flags ─────────────────────────────────
GPU_ARGS=""
if [ "${ENABLE_GPU}" == "nvidia" ]; then
    if [ -c /dev/nvidia0 ]; then
        echo "[kasmvnc] NVIDIA GPU detected via NVIDIA Container Toolkit"
        echo "[kasmvnc] Note: KasmVNC desktop uses software rendering; NVIDIA libs are available for apps"
    else
        echo "[kasmvnc] WARNING: ENABLE_GPU=nvidia but /dev/nvidia0 not found"
        echo "[kasmvnc] Make sure NVIDIA Container Toolkit is installed and Docker is configured"
    fi
elif [ "${ENABLE_GPU}" == "true" ] || [ "${ENABLE_GPU}" == "amd" ] || [ "${ENABLE_GPU}" == "intel" ] || { [ "${ENABLE_GPU}" == "auto" ] && [ -c /dev/dri/renderD128 ]; }; then
    echo "[kasmvnc] Enabling DRI3 hardware 3D acceleration"
    GPU_ARGS="-hw3d -drinode /dev/dri/renderD128"
else
    echo "[kasmvnc] Using software rendering"
fi

# ── Choose port: direct mode or gateway (internal) mode ──────────────
if [ "${VNC_BACKEND}" == "kasmvnc" ]; then
    WEBSOCKET_PORT="${VNC_PORT}"
    echo "[kasmvnc] Starting KasmVNC directly on port ${WEBSOCKET_PORT}..."
else
    WEBSOCKET_PORT="${KASM_INTERNAL_PORT}"
    echo "[kasmvnc] Starting KasmVNC internally on port ${WEBSOCKET_PORT} (gateway on ${VNC_PORT})..."
fi

exec kasmvncserver ":${DISPLAY_NUM}" -geometry "${RESOLUTION}" -depth 24 -websocketPort "${WEBSOCKET_PORT}" ${GPU_ARGS} -fg
