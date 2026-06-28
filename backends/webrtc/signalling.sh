#!/bin/bash
# The webrtcsink signalling server (built from gst-plugins-rs). It brokers the
# WebRTC offer/answer between the streamer (producer) and browsers (consumers)
# over a plain WebSocket. No TLS here -- intended for LAN / localhost use; put a
# reverse proxy in front for remote access.
set -e
SIGNAL_PORT="${SIGNAL_PORT:-8443}"
echo "[signalling] gst-webrtc-signalling-server on 0.0.0.0:${SIGNAL_PORT}"
exec /usr/local/bin/gst-webrtc-signalling-server --host 0.0.0.0 --port "${SIGNAL_PORT}"
