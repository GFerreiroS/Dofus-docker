#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"

echo "[openbox] Waiting for Xorg on :${DISPLAY_NUM}..."
for i in $(seq 1 30); do
    if [ -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ]; then
        echo "[openbox] Xorg is ready, starting openbox..."
        break
    fi
    sleep 0.5
done

export DISPLAY=":${DISPLAY_NUM}"
export HOME=/home/dofus

exec openbox --sm-disable