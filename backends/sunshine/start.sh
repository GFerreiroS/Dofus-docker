#!/bin/bash
# Sunshine backend: GPU-encoded (VA-API) streaming of the X11 desktop for
# Moonlight clients. Captures the same display the game renders into.
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
export DISPLAY=":${DISPLAY_NUM}"
export HOME=/home/dofus

echo "[sunshine] Waiting for X display :${DISPLAY_NUM}..."
for _ in $(seq 1 120); do
    [ -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ] && break
    sleep 0.5
done

CONF_DIR="/home/dofus/.config/sunshine"
mkdir -p "$CONF_DIR"
if [ ! -f "$CONF_DIR/sunshine.conf" ]; then
    cp /opt/backends/sunshine/sunshine.conf "$CONF_DIR/sunshine.conf"
fi

echo "[sunshine] Starting Sunshine (VA-API, capturing :${DISPLAY_NUM})..."
echo "[sunshine] Web UI for pairing/credentials: https://<host>:47990"
exec sunshine "$CONF_DIR/sunshine.conf"
