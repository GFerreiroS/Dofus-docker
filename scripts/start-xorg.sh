#!/bin/bash
set -e

RESOLUTION="${RESOLUTION:-1920x1080}"
RES_W="${RESOLUTION%x*}"
RES_H="${RESOLUTION#*x}"

echo "[xorg] Starting Xorg with dummy driver on :0..."

cat > /etc/X11/xorg.conf.dummy << XORGCONF
Section "ServerFlags"
    Option "AllowMouseOpenFail" "true"
    Option "AutoAddDevices" "false"
    Option "AutoAddGPU" "false"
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
    DefaultDepth 24
    SubSection "Display"
        Depth 24
        Modes "${RESOLUTION}"
        Virtual ${RES_W} ${RES_H}
    EndSubSection
EndSection
XORGCONF

echo "[xorg] Config written to /etc/X11/xorg.conf.dummy"

exec /usr/bin/Xorg :0 \
    -config /etc/X11/xorg.conf.dummy \
    -noreset \
    -novtswitch \
    -sharevts \
    -dpi 96