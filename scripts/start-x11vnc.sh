#!/bin/bash
set -e

RFB_PORT="${RFB_PORT:-5901}"

echo "[x11vnc] Waiting for Xorg on :0..."
for i in $(seq 1 30); do
    if [ -S /tmp/.X11-unix/X0 ]; then
        echo "[x11vnc] Xorg is ready"
        break
    fi
    sleep 0.5
done

echo "[x11vnc] Starting x11vnc on display :0, RFB port ${RFB_PORT}..."

exec x11vnc \
    -display :0 \
    -rfbport "${RFB_PORT}" \
    -shared \
    -forever \
    -nopw \
    -noxdamage \
    -threads \
    -noshm -noshm