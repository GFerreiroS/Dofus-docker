#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
RESOLUTION="${RESOLUTION:-1920x1080}"
RES_W="${RESOLUTION%x*}"
RES_H="${RESOLUTION#*x}"
REFRESH="${REFRESH:-60}"
MODE_NAME="${RES_W}x${RES_H}"

echo "[xorg] Starting Xorg with dummy driver on :${DISPLAY_NUM} (${RES_W}x${RES_H}@${REFRESH})..."

# The dummy driver only exposes a handful of built-in modes; without an
# explicit Modeline matching the requested resolution it silently falls back
# to a smaller mode inside the virtual framebuffer. x11vnc then serves a
# full-size framebuffer where only the top-left corner has content, which
# shows up as a small image surrounded by black ("black/squared" video).
# Generate a CVT modeline for the exact requested resolution so the visible
# mode matches the virtual size.
TIMINGS="$(cvt "${RES_W}" "${RES_H}" "${REFRESH}" 2>/dev/null \
    | grep -i '^Modeline' \
    | sed -E 's/^Modeline[[:space:]]+"[^"]*"[[:space:]]+//')"

if [ -z "${TIMINGS}" ]; then
    echo "[xorg] cvt unavailable; using built-in 1920x1080 timings"
    TIMINGS="173.00 1920 2048 2248 2576 1080 1083 1088 1125 -hsync +vsync"
fi

cat > /etc/X11/xorg.conf.dummy << XORGCONF
Section "ServerFlags"
    Option "AllowMouseOpenFail" "true"
    Option "AutoAddDevices" "false"
    Option "AutoAddGPU" "false"
EndSection

Section "Monitor"
    Identifier "dummy_monitor"
    HorizSync 5.0 - 1000.0
    VertRefresh 5.0 - 200.0
    Modeline "${MODE_NAME}" ${TIMINGS}
EndSection

Section "Device"
    Identifier "dummy"
    Driver "dummy"
    Option "ShadowFB" "true"
    VideoRam 256000
EndSection

Section "Screen"
    Identifier "screen"
    Device "dummy"
    Monitor "dummy_monitor"
    DefaultDepth 24
    SubSection "Display"
        Depth 24
        Modes "${MODE_NAME}"
        Virtual ${RES_W} ${RES_H}
    EndSubSection
EndSection
XORGCONF

echo "[xorg] Config written to /etc/X11/xorg.conf.dummy"

exec /usr/bin/Xorg ":${DISPLAY_NUM}" \
    -config /etc/X11/xorg.conf.dummy \
    -noreset \
    -novtswitch \
    -sharevts \
    -dpi 96