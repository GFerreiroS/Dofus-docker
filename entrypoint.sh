#!/bin/bash
set -e

DISPLAY_NUM="${DISPLAY_NUM:-0}"
RESOLUTION="${RESOLUTION:-1920x1080}"
VNC_PASSWORD="${VNC_PASSWORD:-}"
VNC_PORT="${VNC_PORT:-8080}"
AUDIO_PORT="${AUDIO_PORT:-3000}"
AUDIO_WS_PORT="${AUDIO_WS_PORT:-3001}"
AUDIO_SAMPLE_RATE="${AUDIO_SAMPLE_RATE:-44100}"
AUDIO_BITRATE="${AUDIO_BITRATE:-128k}"
KASM_INTERNAL_PORT="${KASM_INTERNAL_PORT:-8081}"
RFB_PORT="${RFB_PORT:-$((5900 + DISPLAY_NUM))}"
VNC_BACKEND="${VNC_BACKEND:-tigervnc}"
ENABLE_GPU="${ENABLE_GPU:-auto}"
VGL_FPS="${VGL_FPS:-60}"
# x86_64 emulator for the launcher+game on ARM64 hosts (fex|box64|none). Empty on
# x86_64 (VirtualGL path). Default resolved to fex on aarch64 in ankama-launcher.sh.
EMULATOR="${EMULATOR:-}"
USER_ID="${USER_ID:-1000}"
GROUP_ID="${GROUP_ID:-1000}"
MONITOR_PORT="${MONITOR_PORT:-5000}"
SUNSHINE_PORT="${SUNSHINE_PORT:-47989}"
# Multi-instance opt-in: run the Ankama launcher in a private netns (pasta) so
# its hardcoded Zaap IPC ports (26116/26117) don't collide across instances or
# with a host-native launcher under network_mode: host. Default off → unchanged
# single-instance behaviour. Only honoured by the sunshine backend.
ZAAP_ISOLATE="${ZAAP_ISOLATE:-0}"

# Export for Supervisor's %(ENV_*)s expansion
export DISPLAY_NUM RESOLUTION VNC_PORT VNC_PASSWORD AUDIO_PORT AUDIO_WS_PORT ENABLE_GPU
export AUDIO_SAMPLE_RATE AUDIO_BITRATE
export KASM_INTERNAL_PORT RFB_PORT VNC_BACKEND
export USER_ID GROUP_ID VGL_FPS MONITOR_PORT SUNSHINE_PORT ZAAP_ISOLATE EMULATOR
export NVIDIA_VISIBLE_DEVICES NVIDIA_DRIVER_CAPABILITIES
export XDG_RUNTIME_DIR="/run/user/${USER_ID}"
export PULSE_RUNTIME_PATH="/run/user/${USER_ID}"

echo "[entrypoint] Resolution: ${RESOLUTION}"
echo "[entrypoint] Display:    :${DISPLAY_NUM}"
echo "[entrypoint] VNC port:   ${VNC_PORT}"

# ── Map container user to host UID/GID if requested ──────────────────
if [ "$USER_ID" != "1000" ] || [ "$GROUP_ID" != "1000" ]; then
    echo "[entrypoint] Mapping dofus user to UID=${USER_ID} GID=${GROUP_ID}"
    groupmod -g "$GROUP_ID" dofus 2>/dev/null || true
    usermod -u "$USER_ID" -g "$GROUP_ID" dofus 2>/dev/null || true
    # Ajustar propiedad de recursos que el usuario dofus necesita leer/ejecutar
    chown -R dofus:dofus /opt/ankama-launcher-extracted /opt/backends /opt/core /home/dofus/.vnc 2>/dev/null || true
fi

# ── Ensure runtime directories exist (tmpfs resets /run at container start) ─
mkdir -p /run/user/${USER_ID} /home/dofus/.config/pulse
chown -R dofus:dofus /run/user/${USER_ID} /home/dofus/.config
chmod 700 /run/user/${USER_ID}

# ── Ensure home directory ownership (relevant when a volume is mounted) ─
chown -R dofus:dofus /home/dofus

# ── Clear stale Chromium profile lock from a previous container ───────
# The Singleton{Lock,Socket,Cookie} files are keyed to the container hostname,
# which changes on every run, so a lock left in the persisted volume always
# looks "in use by another computer" and blocks Chromium. No Chromium is
# running yet at this point, so removing them is safe.
rm -f /home/dofus/.config/chromium/Singleton* 2>/dev/null || true

# ── Runtime password override ────────────────────────────────────────
# Use the SELECTED backend's own setpasswd.sh when it ships one (TigerVNC's is
# openssl-based; KasmVNC's needs the `vncpasswd` binary). Fall back to KasmVNC's
# only if present (it isn't on the arm64 image — no KasmVNC arm64 .deb), and never
# let a missing/failed password tool crash boot. Aliases resolve below; this only
# needs the raw VNC_BACKEND dir name, which matches for the password-bearing
# browser backends (tigervnc/kasmvnc/x11vnc).
if [ -n "${VNC_PASSWORD}" ]; then
    setpw="/opt/backends/${VNC_BACKEND}/setpasswd.sh"
    [ -x "$setpw" ] || setpw="/opt/backends/kasmvnc/setpasswd.sh"
    if [ -x "$setpw" ]; then
        echo "[entrypoint] Setting VNC password via ${setpw}"
        su - dofus -c "$setpw '${VNC_PASSWORD}'" || echo "[entrypoint] WARN: setpasswd failed (non-fatal)"
    else
        echo "[entrypoint] No setpasswd.sh for backend '${VNC_BACKEND}' — skipping password set"
    fi
fi

# ── Enable backend services from the backend manifest ────────────────
# The Core is backend-agnostic: it reads backends/<backend>/backend.env, which
# declares PROGRAMS (the supervisor programs that backend needs). Adding a new
# backend = drop a backends/<name>/ dir (backend.env + supervisor conf); no edits here.
# Core programs (dbus, pulseaudio, monitor, launcher) are always on.
set_autostart() {  # $1=program, $2=true|false
    local f="/etc/supervisor/conf.d/$1.conf"
    if [ ! -f "$f" ]; then
        echo "[entrypoint] WARN: no supervisor conf for program '$1'"
        return
    fi
    sed -i "s/^autostart=.*/autostart=$2/" "$f"
}

# Resolve backend aliases.
case "${VNC_BACKEND}" in
    native|xorg) VNC_BACKEND="x11vnc" ;;
    moonlight)   VNC_BACKEND="sunshine" ;;
    selkies)     VNC_BACKEND="webrtc" ;;
esac

BACKENDS_DIR="/opt/backends"
MANIFEST="${BACKENDS_DIR}/${VNC_BACKEND}/backend.env"
if [ ! -f "$MANIFEST" ]; then
    echo "[entrypoint] Unknown VNC_BACKEND='${VNC_BACKEND}', falling back to tigervnc"
    VNC_BACKEND="tigervnc"
    MANIFEST="${BACKENDS_DIR}/tigervnc/backend.env"
fi
# shellcheck disable=SC1090
. "$MANIFEST"
echo "[entrypoint] Backend: ${VNC_BACKEND} — ${DESC:-}"

# Every backend-togglable program. Disable all, then enable this backend's set.
TOGGLABLE="xorg openbox x11vnc tigervnc kasmvnc vnc-gateway audio-ws audio-http sunshine"
for _p in $TOGGLABLE; do set_autostart "$_p" false; done
for _p in ${PROGRAMS:-}; do set_autostart "$_p" true; done

if [ "${ENABLE_GPU}" != "false" ] && [ "${ENABLE_GPU}" != "none" ] && [ -c /dev/dri/renderD128 ]; then
    echo "[entrypoint] GPU render node present — game will run under VirtualGL (vglrun -d egl0)"
fi

# ── Make /dev/uinput writable for Moonlight input injection (sunshine only) ─
# Sunshine injects keyboard/mouse via /dev/uinput. Inside the container that
# node is root:root 0660, and Sunshine runs as the non-root `dofus` user, so it
# fails with "Unable to create virtual mouse/keyboard: Permission denied".
# group_add(input) alone doesn't help: supervisor drops supplementary groups,
# and the node's group is root, not input.
#
# WARNING: /dev/uinput is NOT namespaced — it's a global host kernel device.
# Virtual input devices created here register with the HOST kernel input
# subsystem, so on a host running a desktop session the host X/Wayland grabs
# them and the injected input hijacks the host pointer. Only gate this on the
# sunshine backend, and only run Sunshine on a headless host (or a host whose
# desktop seat isn't grabbing evdev). TigerVNC/KasmVNC/x11vnc inject straight
# into the container's X display and never touch the host.
if [ "${VNC_BACKEND}" = sunshine ] && [ -e /dev/uinput ]; then
    # Make `dofus` a real member of the container's `input` group. This is the
    # durable fix: the udevd we start for input hot-plug re-applies the host
    # rule that resets /dev/uinput to `0660 root:input`, reverting any chmod —
    # but group membership survives that. Supervisor calls initgroups when it
    # drops to `dofus`, so it must be in /etc/group (a Docker group_add on the
    # input GID does NOT survive that drop). NOTE: the relevant GID is the
    # CONTAINER's `input` group, not the host's.
    if getent group input >/dev/null 2>&1; then
        usermod -aG input dofus 2>/dev/null || true
    fi
    # Belt-and-suspenders for the brief window before udev re-chowns the node.
    chmod 0666 /dev/uinput 2>/dev/null || true
fi

# Launcher is now on-demand (autostart=false), no config changes needed

# ── Ensure supervisor log directory exists ───────────────────────────
mkdir -p /var/log/supervisor

# ── Launch Supervisor in foreground ──────────────────────────────────
echo "[entrypoint] Starting Supervisor..."
exec supervisord -n -c /etc/supervisor/supervisord.conf
