#!/bin/bash
# The GStreamer capture+encode+WebRTC pipeline.
#
#   waylanddisplaysrc   headless Smithay compositor on the render node (NO DRM
#                       master), creates the Wayland socket the session connects
#                       to, emits DMABuf frames (zero-copy).
#   vapostproc          DMABuf -> VA surface on the GPU (auto-negotiated; do NOT
#                       force memory:DMABuf caps -- the DMA_DRM video-meta path is
#                       buggy and yields not-negotiated).
#   videoconvert ! NV12 hands webrtcsink encoder-ready NV12 (system memory -- it
#                       can't take VAMemory). NB: a *direct* `vapostproc ! NV12`
#                       crashes webrtcsink's codec discovery at 1080p60 with audio
#                       present (VA NV12 download-pool race -> GLib bad-alloc,
#                       reproduced on gst-plugins-rs 0.13 AND 0.14); routing the
#                       NV12 convert through videoconvert dodges it. Verified 0/N.
#   webrtcsink          selects vah264enc (VA-API, GPU) via video-caps=video/x-h264,
#                       runs the WebRTC peer, congestion control, and the
#                       data-channel navigation (browser input -> GstNavigation ->
#                       waylanddisplaysrc virtual input; uinput-free).
#
# Audio is added as an extra webrtcsink pad when a PulseAudio/PipeWire server is
# reachable (best-effort: video still streams if audio is unavailable).
set -e

USER_ID="${USER_ID:-1000}"
export HOME=/home/dofus
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export GST_PLUGIN_PATH="/usr/local/lib/x86_64-linux-gnu/gstreamer-1.0:/usr/local/lib/gstreamer-1.0:${GST_PLUGIN_PATH:-}"
# Producer-side ICE/negotiation diagnostics (correlate with the browser log).
# webrtcbin:4 = INFO: logs ICE connection-state transitions + offer/answer.
export GST_DEBUG="${GST_DEBUG:-1,webrtcbin:4,webrtcsink:4}"
# Log navigation/input events reaching waylanddisplaysrc (debug) so we can see if
# browser mouse/keyboard actually arrive at the compositor.
export RUST_LOG="${RUST_LOG:-info,gst_plugin_wayland_display=debug}"

RES="${RESOLUTION:-1920x1080}"
FPS="${FRAMERATE:-60}"
NODE="${RENDER_NODE:-/dev/dri/renderD128}"
SIGNAL_PORT="${SIGNAL_PORT:-8443}"
BITRATE="${WEBRTC_BITRATE:-20000}"   # kbps
ENCODER="${WEBRTC_ENCODER:-vah264enc}"

# Runtime quality overrides written by the web control panel (/api/quality ->
# webserver.py), each a single value. Present => override the env default. The
# panel restarts this program (supervisorctl) so changes re-negotiate the stream
# (~1-2s reconnect), the WebRTC analogue of the VNC resolution picker.
QDIR="/home/dofus/.webrtc"
[ -r "${QDIR}/resolution" ] && RES="$(cat "${QDIR}/resolution")"
[ -r "${QDIR}/fps" ]        && FPS="$(cat "${QDIR}/fps")"
[ -r "${QDIR}/bitrate" ]    && BITRATE="$(cat "${QDIR}/bitrate")"
W="${RES%x*}"; H="${RES#*x}"
BPS=$(( BITRATE * 1000 ))            # webrtcsink bitrate properties are bits/sec
# ICE: for a SAME-HOST/LAN browser the fastest path is the direct host candidate.
# webrtcsink defaults stun-server to Google STUN, which adds public-reflexive
# (srflx) candidates and makes ICE waste time on internet/NAT-hairpin paths (and
# the browser's mDNS .local candidates can't be resolved by libnice) -> stuck
# "negotiating". Disable STUN by default; set WEBRTC_STUN=stun://host:port only for
# a remote/NAT client. Empty string => libnice uses host candidates only.
STUN="${WEBRTC_STUN-}"

gst-inspect-1.0 waylanddisplaysrc >/dev/null 2>&1 \
    || { echo "[streamer] FATAL: waylanddisplaysrc plugin not found"; exit 1; }
gst-inspect-1.0 webrtcsink >/dev/null 2>&1 \
    || { echo "[streamer] FATAL: webrtcsink plugin not found"; exit 1; }

# Wait for the signalling server (started by its own supervisor program).
echo "[streamer] waiting for signalling server on 127.0.0.1:${SIGNAL_PORT}..."
for _ in $(seq 1 60); do
    (exec 3<>/dev/tcp/127.0.0.1/"${SIGNAL_PORT}") 2>/dev/null && { exec 3>&-; break; }
    sleep 0.5
done

# Best-effort audio: only add the branch once the CAPTURE MONITOR actually exists.
# Critical: audio and video share this one pipeline, so if pulsesrc fails to
# connect (e.g. the sink isn't created yet -> "No such entity") the WHOLE streamer
# dies, taking the compositor down with it (cage then gets "Broken pipe"). audio.sh
# creates dofus_null asynchronously, so wait for dofus_null.monitor specifically
# (not just the server) before wiring audio; fall back to video-only on timeout.
AUDIO_BRANCH=""
export PULSE_SERVER="${PULSE_SERVER:-unix:${XDG_RUNTIME_DIR}/pulse/native}"
MON="${PULSE_MONITOR:-dofus_null.monitor}"
for _ in $(seq 1 30); do
    pactl list short sources 2>/dev/null | grep -q "${MON}" && break
    sleep 0.5
done
if pactl list short sources 2>/dev/null | grep -q "${MON}"; then
    echo "[streamer] capture monitor ${MON} present -> adding audio branch"
    AUDIO_BRANCH="pulsesrc device=${MON} ! queue ! audioconvert ! audioresample ! audio/x-raw,rate=48000,channels=2 ! queue ! ws."
else
    echo "[streamer] ${MON} not available -> video-only"
fi

echo "[streamer] waylanddisplaysrc ${W}x${H}@${FPS} node=${NODE} enc=${ENCODER} bitrate=${BITRATE}kbps stun='${STUN}' -> webrtcsink (signal :${SIGNAL_PORT})"

# webrtcsink picks the highest-ranked H.264 encoder for video-caps=video/x-h264;
# on this host that is vah264enc (GPU). enable-data-channel-navigation carries
# browser input. meta name=dofus is how the web client finds this producer.
# Bitrate: rtpgccbwe (congestion control) isn't installed, so the encoder runs at
# start-bitrate; pin start/min/max to the requested rate to honour the quality knob.
# Build the webrtcsink properties as an ARRAY: an empty stun-server= via `\`-line
# continuation was being mis-parsed so the next property's value was swallowed
# (libnice saw "Stun server 'start-bitrate=...'"); a clean argv token avoids that.
# stun-server is empty by default => host candidates only (fast same-host ICE); it
# is NOT the last token, so even a parser hiccup can't eat the source element.
WS=(
    webrtcsink name=ws
    signaller::uri="ws://127.0.0.1:${SIGNAL_PORT}"
    meta="meta,name=dofus"
    video-caps="video/x-h264"
    audio-caps="audio/x-opus"
    enable-data-channel-navigation=true
    enable-control-data-channel=true
    start-bitrate="${BPS}"
    min-bitrate="${BPS}"
    max-bitrate="${BPS}"
)
# IMPORTANT: only add stun-server when non-empty. gst-launch concatenates argv and
# re-parses, and an EMPTY `stun-server=` swallows the next property's value (libnice
# ended up with stun-server="start-bitrate=..." -> the bitrate never reached the
# encoder, hence blocky video). Omitting it lets webrtcsink use its default STUN,
# which is harmless on host-net (the host candidate wins) and keeps bitrate intact.
[ -n "${STUN}" ] && WS+=( stun-server="${STUN}" )

exec gst-launch-1.0 -v "${WS[@]}" \
    waylanddisplaysrc render-node="${NODE}" \
    ! "video/x-raw,width=${W},height=${H},framerate=${FPS}/1" \
    ! queue ! vapostproc ! videoconvert ! "video/x-raw,format=NV12" \
    ! queue ! ws. \
    ${AUDIO_BRANCH}
