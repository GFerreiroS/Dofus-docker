#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
RFB_PORT="${RFB_PORT:-$((5900 + DISPLAY_NUM))}"

echo "[x11vnc] Waiting for Xorg on :${DISPLAY_NUM}..."
for i in $(seq 1 30); do
    if [ -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ]; then
        echo "[x11vnc] Xorg is ready"
        break
    fi
    sleep 0.5
done

echo "[x11vnc] Starting x11vnc on display :${DISPLAY_NUM}, RFB port ${RFB_PORT}..."

exec x11vnc \
    -display ":${DISPLAY_NUM}" \
    -rfbport "${RFB_PORT}" \
    -shared \
    -forever \
    -nopw \
    -noxdamage \
    -threads \
    -noshm