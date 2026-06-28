#!/bin/bash
# WebRTC backend (Selkies-GStreamer): GPU-encoded (VA-API) WebRTC stream of the
# X11 desktop, served to a plain browser. Like Sunshine it captures the shared
# Xorg-dummy display the game renders into and GPU-encodes it — but input is
# injected via XTEST straight into THIS container's X server (no /dev/uinput),
# so it's safe on a desktop host and multibox-safe, exactly like the VNC
# backends. Selkies serves its own HTML5 web app + WebSocket signaling on
# --port, so there's no gateway and no nginx in front of it.
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
VNC_PORT="${VNC_PORT:-8080}"
VNC_PASSWORD="${VNC_PASSWORD:-dofus123}"
USER_ID="${USER_ID:-1000}"
VGL_FPS="${VGL_FPS:-60}"
ENABLE_GPU="${ENABLE_GPU:-auto}"
export HOME=/home/dofus
export DISPLAY=":${DISPLAY_NUM}"

# ── Audio ──────────────────────────────────────────────────────────────
# Selkies records the DEFAULT sink's monitor. start-pulse.sh makes dofus_null
# the default sink for every backend, and ankama-launcher.sh pins the game to
# dofus_null, so Selkies captures the game audio with no extra config.
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"
export PULSE_SERVER="${PULSE_SERVER:-unix:/run/user/${USER_ID}/native}"

# GStreamer comes from Debian's system packages (python3-gst-1.0 + the
# gstreamer1.0-plugins-* set), NOT the upstream /opt/gstreamer tarball: those
# tarballs are Ubuntu-only and ship Python-3.10/3.12 GStreamer bindings that
# can't load on bookworm's Python 3.11 ("cannot import name '_gi_gst'"). The
# system GStreamer (1.22) has vah264enc, webrtcbin and libnice. See docs/webrtc.md.

# ── Encoder: AMD/Intel VA-API H.264 when a render node is present ───────
# VA-API is the whole point of this backend — GPU-encoded WebRTC is what makes
# it smoother than VNC's CPU Tight encoding. Override with SELKIES_ENCODER:
#   - vah264lpenc : GPUs that only do low-power (VAEntrypointEncSliceLP) H.264
#   - vah265enc   : HEVC if the client decodes it
#   - x264enc     : force software (no GPU / debugging)
if [ -z "${SELKIES_ENCODER:-}" ]; then
    if [ "${ENABLE_GPU}" != false ] && [ "${ENABLE_GPU}" != none ] \
            && [ -c /dev/dri/renderD128 ]; then
        SELKIES_ENCODER=vah264enc
    else
        SELKIES_ENCODER=x264enc
    fi
fi
export SELKIES_ENCODER

# Resolution is locked to the server framebuffer (same model as the VNC
# backends); don't let the browser resize the remote desktop.
export SELKIES_ENABLE_RESIZE="${SELKIES_ENABLE_RESIZE:-false}"

# ── Quality / bitrate ──────────────────────────────────────────────────
# Selkies' default video bitrate is a conservative 8000 kbps. The encode is on
# the GPU and the link is local, so we can afford a lot more for a crisp image —
# default 16 Mbps. Runtime-adjustable from the web UI's settings panel (gear
# icon → Video Bitrate), or pin a different default via SELKIES_VIDEO_BITRATE.
export SELKIES_VIDEO_BITRATE="${SELKIES_VIDEO_BITRATE:-16000}"

# ── Keyframe interval (fixes the "green screen when entering") ──────────
# Selkies' default keyframe_distance=-1 sets vah264enc key-int-max=1024 (~17s at
# 60fps), so a new browser sees undecodable green until the first IDR. AMD VA-API
# honours on-demand (PLI) keyframes unreliably, so we force a PERIODIC keyframe:
# entry and any glitch recover within this many seconds. 2s is a good balance for
# a 2D game (negligible quality pulse). Set -1 for pure low-latency (green entry).
export SELKIES_KEYFRAME_DISTANCE="${SELKIES_KEYFRAME_DISTANCE:-2.0}"

echo "[selkies] Waiting for X display :${DISPLAY_NUM}..."
for _ in $(seq 1 120); do
    [ -S "/tmp/.X11-unix/X${DISPLAY_NUM}" ] && break
    sleep 0.5
done

# Clear any stale GStreamer plugin cache from a previous build/run.
rm -rf "${HOME}/.cache/gstreamer-1.0" 2>/dev/null || true

echo "[selkies] Starting Selkies-GStreamer on :${VNC_PORT} (encoder=${SELKIES_ENCODER}, fps=${VGL_FPS}, capturing :${DISPLAY_NUM})"
echo "[selkies] Browser: http://<host>:${VNC_PORT}/  (user: dofus)"

# ── ICE: default to a DIRECT local path (no STUN/TURN) ─────────────────
# Selkies' built-in defaults point STUN at Google and TURN at a PUBLIC relay
# (openrelay.metered.ca). On the same host that's actively harmful: STUN adds
# reflexive (public-IP) candidates and round-trips that slow the connection, and
# media can end up relayed through the internet → "not smooth even on localhost".
# We run with host networking, so real 127.0.0.1/LAN host candidates exist; clear
# STUN/TURN so ICE uses them directly. Set SELKIES_STUN_HOST / SELKIES_TURN_HOST
# (+ creds) to re-enable for remote/NAT access. See docs/webrtc.md.
exec selkies-gstreamer \
    --addr=0.0.0.0 \
    --port="${VNC_PORT}" \
    --web_root=/opt/gst-web \
    --encoder="${SELKIES_ENCODER}" \
    --framerate="${VGL_FPS}" \
    --enable_resize="${SELKIES_ENABLE_RESIZE}" \
    --enable_basic_auth=true \
    --basic_auth_user=dofus \
    --basic_auth_password="${VNC_PASSWORD}" \
    --stun_host="${SELKIES_STUN_HOST:-}" \
    --stun_port="${SELKIES_STUN_PORT:-}" \
    --turn_host="${SELKIES_TURN_HOST:-}" \
    --turn_rest_uri="${SELKIES_TURN_REST_URI:-}" \
    --turn_shared_secret="${SELKIES_TURN_SHARED_SECRET:-}" \
    --turn_username="${SELKIES_TURN_USERNAME:-}" \
    --turn_password="${SELKIES_TURN_PASSWORD:-}"
