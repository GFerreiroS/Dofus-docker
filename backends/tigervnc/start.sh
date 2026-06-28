#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-1}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_PASSWORD="${VNC_PASSWORD:-dofus123}"
RFB_PORT="${RFB_PORT:-5901}"
ENABLE_GPU="${ENABLE_GPU:-auto}"

# Runtime resolution override, set from the web UI via the gateway. Takes
# precedence over the RESOLUTION env so the user's choice survives restarts.
RES_FILE="/home/dofus/.vnc/resolution"
if [ -f "$RES_FILE" ]; then
    _override="$(tr -d '[:space:]' < "$RES_FILE" 2>/dev/null)"
    if printf '%s' "$_override" | grep -Eq '^[0-9]+x[0-9]+$'; then
        RESOLUTION="$_override"
        echo "[tigervnc] Using resolution override from $RES_FILE: $RESOLUTION"
    fi
fi

# RFB port defaults to 5900 + display number when not explicitly set
if [ -z "${RFB_PORT}" ]; then
    RFB_PORT=$((5900 + DISPLAY_NUM))
fi

echo "[tigervnc] Cleaning up stale lock files for display :${DISPLAY_NUM}..."
rm -f "/tmp/.X${DISPLAY_NUM}-lock"
rm -f "/tmp/.X11-unix/X${DISPLAY_NUM}"

# Authentication is performed by the gateway via HTTP Basic Auth, so TigerVNC
# itself runs without VNC password. The password file is kept for backwards
# compatibility only.
# mkdir -p /home/dofus/.vnc
# if [ ! -f /home/dofus/.vnc/passwd ] || [ -n "${VNC_PASSWORD}" ]; then
#     echo "[tigervnc] Setting VNC password..."
#     /opt/backends/tigervnc/setpasswd.sh "${VNC_PASSWORD}" || true
# fi

# ── Detect GPU and build extra flags ─────────────────────────────────
# TigerVNC itself does not have GPU flags like KasmVNC; acceleration is
# provided by the X11/Mesa stack. VirtualGL could be added later.
if [ "${ENABLE_GPU}" == "nvidia" ]; then
    if [ -c /dev/nvidia0 ]; then
        echo "[tigervnc] NVIDIA GPU visible; Mesa will use it for GL if configured"
    else
        echo "[tigervnc] WARNING: ENABLE_GPU=nvidia but /dev/nvidia0 not found"
    fi
elif [ "${ENABLE_GPU}" == "true" ] || [ "${ENABLE_GPU}" == "amd" ] || [ "${ENABLE_GPU}" == "intel" ] || { [ "${ENABLE_GPU}" == "auto" ] && [ -c /dev/dri/renderD128 ]; }; then
    echo "[tigervnc] DRI device available; Mesa DRI/VA-API acceleration enabled"
else
    echo "[tigervnc] Using software rendering (Mesa llvmpipe)"
fi

echo "[tigervnc] Starting TigerVNC on display :${DISPLAY_NUM}, RFB port ${RFB_PORT}..."

exec tigervncserver ":${DISPLAY_NUM}" \
    -fg \
    -desktop "Dofus Container" \
    -geometry "${RESOLUTION}" \
    -depth 24 \
    -rfbport "${RFB_PORT}" \
    -SecurityTypes None \
    -AlwaysShared \
    -AcceptKeyEvents \
    -AcceptPointerEvents \
    -AcceptSetDesktopSize \
    -- openbox-session
