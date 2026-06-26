#!/usr/bin/env python3
"""Shared PulseAudio helpers for the VNC audio backend."""

import os
import subprocess
import sys
import time

PULSE_SINK_NAME = os.environ.get("PULSE_SINK_NAME", "dofus_null")
SAMPLE_RATE = int(os.environ.get("AUDIO_SAMPLE_RATE", "44100"))


def run_cmd(cmd, check=True, timeout=10):
    try:
        result = subprocess.run(
            cmd, capture_output=True, text=True, check=check, timeout=timeout
        )
        return result.stdout.strip()
    except subprocess.CalledProcessError as e:
        print(
            f"[pulse] Command failed: {' '.join(cmd)}\n{e.stderr.strip()}",
            file=sys.stderr,
        )
        return ""


def run_shell_cmd(cmd, check=True, timeout=10):
    try:
        result = subprocess.run(
            cmd, shell=True, capture_output=True, text=True, check=check, timeout=timeout
        )
        return (result.stdout + result.stderr).strip()
    except subprocess.CalledProcessError as e:
        print(f"[pulse] Shell command failed: {cmd}\n{e.stderr.strip()}", file=sys.stderr)
        return ""


def _write_low_latency_config():
    """Write low-latency PulseAudio daemon config."""
    config_dir = os.path.expanduser("~/.config/pulse")
    os.makedirs(config_dir, exist_ok=True)
    config_path = os.path.join(config_dir, "daemon.conf")
    # Always write to ensure dl-search-path is correct
    with open(config_path, "w") as f:
        f.write("""daemonize = no
fail = yes
allow-module-loading = yes
allow-exit = yes
use-pid-file = yes
system-instance = no
local-server-type = user
enable-shm = yes
enable-memfd = yes
shm-size-bytes = 0
lock-memory = no
cpu-limit = no
high-priority = yes
nice-level = -5
; realtime-scheduling requires CAP_SYS_NICE which we may not have
; realtime-scheduling = yes
; realtime-priority = 5
exit-idle-time = -1
scache-idle-time = 20
dl-search-path = /usr/lib/pulse-16.1+dfsg1/modules
load-default-script-file = yes
default-script-file = /etc/pulse/default.pa
log-target = auto
log-level = notice
log-meta = no
log-time = no
log-backtrace = 0
resample-method = speex-float-0
avoid-resampling = true
enable-remixing = yes
remixing-use-all-sink-channels = yes
default-fragments = 4
default-fragment-size-msec = 25
default-sample-rate = 44100
alternate-sample-rate = 48000
""")
    print(f"[pulse] Wrote low-latency config to {config_path}")

def ensure_pulseaudio():
    """Ensure a PulseAudio daemon is running for the current user."""
    _write_low_latency_config()
    if not run_cmd(["pulseaudio", "--check"], check=False):
        print("[pulse] Starting PulseAudio daemon...")
        subprocess.Popen(
            ["pulseaudio", "--daemonize=no", "--log-target=stderr", "--disallow-exit"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    for _ in range(30):
        if run_cmd(["pactl", "list", "sinks", "short"], check=False):
            print("[pulse] PulseAudio daemon ready")
            return True
        time.sleep(0.5)
    print("[pulse] ERROR: PulseAudio did not become ready", file=sys.stderr)
    return False


def load_null_sink():
    """Load the dofus_null sink if it is not already loaded."""
    sinks = run_cmd(["pactl", "list", "sinks", "short"], check=False)
    if PULSE_SINK_NAME not in sinks:
        print(f"[pulse] Loading null sink '{PULSE_SINK_NAME}'...")
        run_shell_cmd(
            f"pactl load-module module-null-sink "
            f"sink_name={PULSE_SINK_NAME} "
            f"sink_properties=device.description=DofusVirtualAudio "
            f"rate={SAMPLE_RATE}",
            check=False,
        )
    # If an auto_null sink was created by PulseAudio, keep it; it is harmless.
    run_cmd(["pactl", "set-default-sink", PULSE_SINK_NAME], check=False)
    return True


def setup():
    """Prepare PulseAudio and the virtual sink."""
    if not ensure_pulseaudio():
        return False
    time.sleep(1)
    return load_null_sink()


if __name__ == "__main__":
    ok = setup()
    sys.exit(0 if ok else 1)
