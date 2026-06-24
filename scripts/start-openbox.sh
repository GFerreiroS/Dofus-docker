#!/bin/bash
set -e

echo "[openbox] Waiting for Xorg on :0..."
for i in $(seq 1 30); do
    if [ -S /tmp/.X11-unix/X0 ]; then
        echo "[openbox] Xorg is ready, starting openbox..."
        break
    fi
    sleep 0.5
done

export DISPLAY=:0
export HOME=/home/dofus

exec openbox --sm-disable