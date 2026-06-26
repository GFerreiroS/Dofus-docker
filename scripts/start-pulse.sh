#!/bin/bash
# Dedicated PulseAudio daemon + virtual sink, used by every backend.
# Runs in the foreground so supervisor manages it. The VNC audio servers
# (audio-ws/audio-http) detect this running daemon and just reuse the sink.
set -e

export HOME=/home/dofus
USER_ID="${USER_ID:-1000}"
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"
mkdir -p "$XDG_RUNTIME_DIR"

# Write the shared low-latency daemon config.
python3 -c "import sys; sys.path.insert(0,'/opt/backends/vnc/audio'); import pulse; pulse._write_low_latency_config()" || true

# Load the virtual sink once the daemon is up (background).
(
    for _ in $(seq 1 30); do
        pactl info >/dev/null 2>&1 && break
        sleep 0.5
    done
    if ! pactl list sinks short 2>/dev/null | grep -q dofus_null; then
        pactl load-module module-null-sink sink_name=dofus_null \
            sink_properties=device.description=DofusVirtualAudio rate=44100 || true
    fi
    pactl set-default-sink dofus_null || true
) &

exec pulseaudio --daemonize=no --log-target=stderr --disallow-exit
