#!/bin/bash
# Wrapper to launch Ankama Launcher with proper DBus session

set -e

# Ensure XDG_RUNTIME_DIR exists and has correct ownership
USER_ID="${USER_ID:-$(id -u)}"
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"
mkdir -p "/run/user/${USER_ID}"
chown "$(id -u)":"$(id -g)" "/run/user/${USER_ID}" 2>/dev/null || true

# Start DBus session bus
eval "$(dbus-launch --sh-syntax --exit-with-session)"
export DBUS_SESSION_BUS_ADDRESS

# Launch Ankama Launcher
exec /opt/ankama-launcher-extracted/zaap \
    --no-sandbox \
    --disable-setuid-sandbox \
    --disable-dev-shm-usage \
    --disable-gpu \
    --single-process