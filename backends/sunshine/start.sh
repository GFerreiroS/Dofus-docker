#!/bin/bash
# Sunshine backend: GPU-encoded (VA-API) streaming of the X11 desktop for
# Moonlight clients. Captures the same display the game renders into.
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
SUNSHINE_PORT="${SUNSHINE_PORT:-47989}"
export DISPLAY=":${DISPLAY_NUM}"
export HOME=/home/dofus

echo "[sunshine] Waiting for X display :${DISPLAY_NUM}..."
for _ in $(seq 1 120); do
    [ -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ] && break
    sleep 0.5
done

CONF_DIR="/home/dofus/.config/sunshine"
CONF="$CONF_DIR/sunshine.conf"
mkdir -p "$CONF_DIR"
if [ ! -f "$CONF" ]; then
    cp /opt/backends/sunshine/sunshine.conf "$CONF"
fi

# Pin the base port for this instance (Moonlight derives HTTPS/web/video/etc.
# as offsets from it). Multi-instance = a different SUNSHINE_PORT per container.
# Always reconcile it so an env change takes effect even on an existing conf.
if grep -qE '^[[:space:]]*port[[:space:]]*=' "$CONF"; then
    sed -i "s|^[[:space:]]*port[[:space:]]*=.*|port = ${SUNSHINE_PORT}|" "$CONF"
else
    printf '\nport = %s\n' "${SUNSHINE_PORT}" >> "$CONF"
fi

echo "[sunshine] Starting Sunshine (VA-API, capturing :${DISPLAY_NUM}, base port ${SUNSHINE_PORT})..."
echo "[sunshine] Web UI for pairing/credentials: https://<host>:$((SUNSHINE_PORT + 1))"
exec sunshine "$CONF"
