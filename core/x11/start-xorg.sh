#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_BACKEND="${VNC_BACKEND:-tigervnc}"
RES_W="${RESOLUTION%x*}"
RES_H="${RESOLUTION#*x}"
REFRESH="${REFRESH:-60}"
MODE_NAME="${RES_W}x${RES_H}"

# Input handling differs by backend:
#  - x11vnc injects into this X via XTEST (no real input devices needed) →
#    keep AutoAddDevices off so Xorg doesn't grab host evdev devices.
#  - sunshine (Moonlight) injects via /dev/uinput → the kernel makes evdev nodes
#    that THIS Xorg must read, so AutoAddDevices must be on and udev must run to
#    hot-plug the virtual mouse/keyboard/touch as Sunshine creates them.
AUTOADD="false"
if [ "${VNC_BACKEND}" = sunshine ]; then
    AUTOADD="true"
    echo "[xorg] sunshine backend → starting udev so Xorg hot-plugs Moonlight input devices"
    mkdir -p /run/udev
    if [ -x /lib/systemd/systemd-udevd ]; then
        /lib/systemd/systemd-udevd --daemon 2>/dev/null || true
        udevadm trigger --subsystem-match=input --action=add 2>/dev/null || true
    fi
fi

echo "[xorg] Starting Xorg with dummy driver on :${DISPLAY_NUM} (${RES_W}x${RES_H}@${REFRESH}), AutoAddDevices=${AUTOADD}..."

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
    Option "AutoAddDevices" "${AUTOADD}"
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

# Sunshine creates BOTH a relative and an absolute pointer (plus pen + touch on
# connect). On a headless dummy Xorg the ABSOLUTE pointer is the broken one:
#   - Sunshine self-scales client→screen coordinates in client_to_touchport(),
#     and on a virtual display that mapping confines the cursor to a fraction of
#     the screen and snaps it to an edge (observed: usable ~10% then pinned).
#   - Upstream confirms only absolute is affected; RELATIVE ("trackpad") input
#     maps correctly (LizardByte/Sunshine#3696). #4273 is a separate absolute
#     scaling regression (avoided by the v2025.122.141614 pin, see Dockerfile).
# So we IGNORE the absolute pointer (+ pen + touch) and drive everything through
# the RELATIVE "Mouse passthrough" device. To get clean 1:1 motion we also turn
# OFF libinput pointer acceleration on it (flat profile, speed 0) — libinput's
# default adaptive accel curve is what produced the earlier ramping/drift.
# ⇒ In Moonlight: turn "Optimize mouse for remote desktop" OFF and let it capture
#   the pointer (relative/game mouse mode) so events go to this relative device.
mkdir -p /etc/X11/xorg.conf.d
if [ "${VNC_BACKEND}" = sunshine ]; then
    cat > /etc/X11/xorg.conf.d/99-sunshine-input.conf << 'INPUTCONF'
Section "InputClass"
    Identifier "sunshine relative mouse no accel"
    MatchProduct "Mouse passthrough"
    MatchIsPointer "on"
    Driver "libinput"
    Option "AccelProfile" "flat"
    Option "AccelSpeed" "0"
EndSection
Section "InputClass"
    Identifier "sunshine ignore absolute pointer"
    MatchProduct "Mouse passthrough (absolute)"
    Option "Ignore" "on"
EndSection
Section "InputClass"
    Identifier "sunshine ignore pen"
    MatchProduct "Pen passthrough"
    Option "Ignore" "on"
EndSection
Section "InputClass"
    Identifier "sunshine ignore touch"
    MatchProduct "Touch passthrough"
    Option "Ignore" "on"
EndSection
INPUTCONF
    echo "[xorg] Wrote 99-sunshine-input.conf (relative mouse, no accel; Moonlight 'Optimize for remote desktop' OFF + capture)"
else
    rm -f /etc/X11/xorg.conf.d/99-sunshine-input.conf 2>/dev/null || true
fi

exec /usr/bin/Xorg ":${DISPLAY_NUM}" \
    -config /etc/X11/xorg.conf.dummy \
    -noreset \
    -novtswitch \
    -sharevts \
    -dpi 96