#!/bin/bash
# Serves the browser client on VNC_PORT with HTTP Basic Auth (dofus / VNC_PASSWORD):
#   /                         -> backends/webrtc/web/index.html (SIGNAL_PORT injected)
#   /gstwebrtc-api/...        -> the built gstwebrtc-api dist (JS the client loads)
# The signalling WebSocket is a separate port (SIGNAL_PORT) the client dials directly.
set -e

VNC_PORT="${VNC_PORT:-8080}"
SIGNAL_PORT="${SIGNAL_PORT:-8443}"
VNC_PASSWORD="${VNC_PASSWORD:-dofus123}"
WEB_ROOT="/opt/webrtc/webroot"

# Assemble the served tree: client at /, gstwebrtc-api dist under /gstwebrtc-api.
mkdir -p "${WEB_ROOT}/gstwebrtc-api"
cp -f /opt/gstwebrtc-api/* "${WEB_ROOT}/gstwebrtc-api/" 2>/dev/null || true
# Inject the signalling port into the client (window.SIGNAL_PORT) before the api script.
sed "s#<script src=\"/gstwebrtc-api/#<script>window.SIGNAL_PORT=${SIGNAL_PORT};</script>\n  <script src=\"/gstwebrtc-api/#" \
    /opt/webrtc/web/index.html > "${WEB_ROOT}/index.html"

echo "[webserver] serving ${WEB_ROOT} on :${VNC_PORT} (basic auth user=dofus)"
exec python3 /opt/webrtc/webserver.py "${VNC_PORT}" "${WEB_ROOT}" "dofus" "${VNC_PASSWORD}"
