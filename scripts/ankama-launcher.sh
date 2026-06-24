#!/bin/bash
# Wrapper to launch Ankama Launcher with proper DBus session

set -e

# Ensure XDG_RUNTIME_DIR exists and has correct ownership
mkdir -p /run/user/1000
chown dofus:dofus /run/user/1000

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