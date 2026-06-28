#!/bin/bash
# Headless PulseAudio daemon + virtual sink (mirrors the debian image's
# start-pulse.sh). PipeWire needs a dbus session/logind seat and crashes in this
# bare container, so we use plain PulseAudio: it runs daemonless, makes a
# `dofus_null` sink the default, the game plays into it, and the streamer captures
# `dofus_null.monitor`. Never blocks video (the streamer falls back to video-only).
set -e
USER_ID="${USER_ID:-1000}"
export HOME=/home/dofus
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="${XDG_RUNTIME_DIR}/pulse"
mkdir -p "${XDG_RUNTIME_DIR}"

# Create the capture sink once the daemon is up.
(
    for _ in $(seq 1 30); do pactl info >/dev/null 2>&1 && break; sleep 0.5; done
    if ! pactl list sinks short 2>/dev/null | grep -q dofus_null; then
        pactl load-module module-null-sink sink_name=dofus_null \
            sink_properties=device.description=DofusVirtualAudio rate=48000 || true
    fi
    pactl set-default-sink dofus_null || true
    echo "[audio] PulseAudio up; default sink = dofus_null"
) &

exec pulseaudio --daemonize=no --log-target=stderr --disallow-exit --exit-idle-time=-1
