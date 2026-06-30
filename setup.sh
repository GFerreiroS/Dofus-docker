#!/usr/bin/env bash
#
# Interactive setup for the Dofus container.
#
# - Lets you pick a streaming backend (read from backends/*/backend.env).
# - Asks a few key options (resolution, password).
# - Auto-detects host GPU devices / group GIDs / uinput.
# - Writes .env and a host-specific docker-compose.override.yml, keeping
#   docker-compose.yml a pure, committable template.
#
# Re-run any time to change the backend or settings.

cd "$(dirname "$0")" || exit 1

BACKENDS_DIR="backends"
ENV_FILE=".env"
OVERRIDE_FILE="docker-compose.override.yml"

bold()  { printf '\033[1m%s\033[0m\n' "$*"; }
info()  { printf '  %s\n' "$*"; }

# ── Helpers ──────────────────────────────────────────────────────────
get_env() {  # current value of KEY in .env (empty if unset)
    [ -f "$ENV_FILE" ] && grep -E "^$1=" "$ENV_FILE" 2>/dev/null | head -1 | cut -d= -f2-
}

set_env() {  # set KEY=VALUE in .env (replace or append)
    local key="$1" val="$2"
    if [ -f "$ENV_FILE" ] && grep -qE "^${key}=" "$ENV_FILE"; then
        sed -i "s|^${key}=.*|${key}=${val}|" "$ENV_FILE"
    else
        printf '%s=%s\n' "$key" "$val" >> "$ENV_FILE"
    fi
}

ask() {  # ask "Prompt" "default" -> echoes answer (default if empty)
    local prompt="$1" def="$2" ans
    read -r -p "$prompt [$def]: " ans
    printf '%s' "${ans:-$def}"
}

# ── Intro ────────────────────────────────────────────────────────────
bold "Dofus container setup"
echo

if [ ! -d "$BACKENDS_DIR" ]; then
    echo "ERROR: $BACKENDS_DIR not found. Run this from the project root." >&2
    exit 1
fi

# Seed .env from the example on first run.
if [ ! -f "$ENV_FILE" ] && [ -f ".env.example" ]; then
    cp .env.example "$ENV_FILE"
    info "Created $ENV_FILE from .env.example"
fi

# ── 1. Backend selection ─────────────────────────────────────────────
bold "1) Choose a streaming backend:"
names=()
descs=()
i=0
for f in "$BACKENDS_DIR"/*/backend.env; do
    [ -f "$f" ] || continue
    name="$(basename "$(dirname "$f")")"
    desc="$( . "$f"; printf '%s' "${DESC:-$name}" )"
    client="$( . "$f"; printf '%s' "${CLIENT:-}" )"
    names+=("$name")
    descs+=("$desc")
    i=$((i + 1))
    printf '   %d) %-9s %s\n' "$i" "$name" "$desc"
    [ -n "$client" ] && printf '        ↳ %s\n' "$client"
done

current_backend="$(get_env VNC_BACKEND)"
default_idx=1
for n in "${!names[@]}"; do
    [ "${names[$n]}" = "$current_backend" ] && default_idx=$((n + 1))
done

choice=""
while :; do
    choice="$(ask "Backend number" "$default_idx")"
    case "$choice" in
        ''|*[!0-9]*) ;;
        *) [ "$choice" -ge 1 ] && [ "$choice" -le "${#names[@]}" ] && break ;;
    esac
    echo "   Please enter a number between 1 and ${#names[@]}."
done
backend="${names[$((choice - 1))]}"
info "Selected: $backend"
echo

# ── Guard: only ONE Sunshine instance per host ───────────────────────
# Sunshine injects input through the host's GLOBAL /dev/uinput, and the Linux
# input subsystem isn't namespaced — so two Sunshine instances cross-drive each
# other's mouse/keyboard (inputtino stamps no per-instance UNIQ; see
# docs/multi-instance-sunshine.md). Refuse to configure a second one. (VNC
# backends are unaffected — XTEST into their own Xvnc — so they multibox freely,
# and 1× Sunshine + N× VNC is fine.)
if [ "$backend" = sunshine ]; then
    running="$(pgrep -x sunshine 2>/dev/null | tr '\n' ' ' || true)"
    if [ -n "${running// /}" ]; then
        echo "  ✖ A Sunshine instance is already running on this host (pid(s): ${running})."
        echo "    Two Sunshine instances would cross-drive each other's mouse and keyboard"
        echo "    — input isolation isn't available yet (see docs/multi-instance-sunshine.md)."
        echo "    Stop the running one first:"
        echo "        docker compose down            # if it's a dofus-docker container"
        echo "        (or quit your native Sunshine)"
        echo "    To run several Dofus at once, use the TigerVNC backend instead."
        exit 1
    fi
fi

# ── 2. Common options ────────────────────────────────────────────────
bold "2) Options:"
resolution="$(ask "Resolution (WxH)" "$(get_env RESOLUTION)")"
[ -z "$resolution" ] && resolution="1280x720"
password="$(ask "VNC password (browser backends, min 6 chars)" "$(get_env VNC_PASSWORD)")"
[ -z "$password" ] && password="dofus123"
echo

# ── 2b. Instance identity (multi-instance / Dofus multiboxing) ───────
# Run several copies as separate compose projects (each its own dir + .env).
# A unique container name + a host-port offset keep instances from colliding;
# the named volume is auto-namespaced by the compose project, so each instance
# keeps its own Ankama/account data with no extra config.
bold "2b) Instance (for running several copies / multiboxing):"
cur_name="$(get_env INSTANCE_NAME)"; [ -z "$cur_name" ] && cur_name="dofus"
instance_name="$(ask "Instance name (unique container name)" "$cur_name")"
idx="$(ask "Instance index — 0,1,2… spaces all host ports by 100" "0")"
case "$idx" in ''|*[!0-9]*) idx=0 ;; esac
step=$((idx * 100))
vnc_port=$((8080 + step))
monitor_port=$((5000 + step))
audio_port=$((3000 + step))
audio_ws_port=$((3001 + step))
sunshine_port=$((47989 + step))   # Moonlight derives the rest as offsets
signal_port=$((8443 + step))      # webrtc backend's signalling WebSocket
info "Ports → web:$vnc_port  monitor:$monitor_port  audio:$audio_port  sunshine-base:$sunshine_port"
echo

# ── 3. Host GPU / device detection ───────────────────────────────────
bold "3) Detecting host GPU / devices:"
has_dri=0;   [ -e /dev/dri ] && has_dri=1
has_uinput=0; [ -e /dev/uinput ] && has_uinput=1
has_nvidia=0; { command -v nvidia-smi >/dev/null 2>&1 || [ -e /dev/nvidia0 ]; } && has_nvidia=1
video_gid="$(getent group video 2>/dev/null | cut -d: -f3)"
render_gid="$(getent group render 2>/dev/null | cut -d: -f3)"
input_gid="$(getent group input 2>/dev/null | cut -d: -f3)"

# ── 3a. Architecture: x86_64 (VirtualGL) vs aarch64 (FEX-emu + Mali) ──
# On ARM64 the launcher + Dofus are x86_64 binaries with no native ARM build, so
# they're CPU-emulated (FEX-emu) and the GPU is reached via FEX thunks to the
# native Mali driver — the image, platform, emulator and GPU device all differ.
# See docs/arm64.md.
arch="$(uname -m)"
is_arm=0; case "$arch" in aarch64|arm64) is_arm=1 ;; esac
has_mali=0; [ -e /dev/mali0 ] && has_mali=1
info "Host arch: ${arch} $([ $is_arm = 1 ] && echo '→ ARM64: FEX-emu + Mali image (Dockerfile.arm64)' || echo '→ x86_64: default image')"
[ "$is_arm" = 1 ] && info "Mali GPU (/dev/mali0): $([ $has_mali = 1 ] && echo yes || echo 'no — game will fall back to llvmpipe (software)')"

# Is a graphical session active on the host? If so, Sunshine's uinput input
# would be grabbed by the host desktop and hijack the real pointer — so we must
# NOT pass /dev/uinput on a desktop host.
desktop_active=0
{ [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; } && desktop_active=1
[ "$desktop_active" = 0 ] && ls /tmp/.X11-unix/X* >/dev/null 2>&1 && desktop_active=1
if [ "$desktop_active" = 0 ]; then
    for _proc in Xorg Xwayland gnome-shell kwin_x11 kwin_wayland sway Hyprland plasmashell; do
        pgrep -x "$_proc" >/dev/null 2>&1 && { desktop_active=1; break; }
    done
fi

info "DRI (/dev/dri):     $([ $has_dri = 1 ] && echo yes || echo no)"
info "NVIDIA:             $([ $has_nvidia = 1 ] && echo yes || echo no)"
info "uinput (/dev/uinput): $([ $has_uinput = 1 ] && echo yes || echo 'no (run: sudo modprobe uinput)')"
info "Host desktop session: $([ $desktop_active = 1 ] && echo 'YES (Sunshine input unsafe)' || echo 'no (headless)')"
info "video GID: ${video_gid:-none}   render GID: ${render_gid:-none}   input GID: ${input_gid:-none}"
echo

# ── 3b. Sunshine input safety (uinput vs host hijack) ────────────────
# sunshine_uinput: whether to pass /dev/uinput (full keyboard/mouse) into the
# container. /dev/uinput is NOT namespaced, so on a host with an active desktop
# Sunshine's virtual devices are grabbed by the host and hijack the real pointer.
sunshine_uinput=0
if [ "$backend" = sunshine ]; then
    if [ "$has_uinput" = 0 ]; then
        echo "  ⚠ Sunshine needs /dev/uinput for input. Run 'sudo modprobe uinput'"
        echo "    (persist: 'echo uinput | sudo tee /etc/modules-load.d/uinput.conf'), then re-run setup."
        echo "    Continuing in VIDEO-ONLY mode (no input)."
        echo
    elif [ "$desktop_active" = 1 ]; then
        bold "  ⚠ Sunshine on a host with an active desktop:"
        echo "    /dev/uinput is a GLOBAL host device. Passing it lets Sunshine inject"
        echo "    input — but the host desktop grabs it and SECUESTRA tu ratón real."
        echo "    Recommended here: VIDEO-ONLY test (measure latency/FPS/quality, no input)."
        ans="$(ask "Pass /dev/uinput anyway? Hijacks your desktop pointer (y/N)" "N")"
        case "$ans" in [yY]*) sunshine_uinput=1 ;; *) sunshine_uinput=0 ;; esac
    else
        # Headless host: safe to give Sunshine full input.
        sunshine_uinput=1
    fi
    if [ "$sunshine_uinput" = 1 ]; then
        info "Sunshine: FULL input (/dev/uinput passed) — only safe on a headless host."
    else
        info "Sunshine: VIDEO-ONLY (no /dev/uinput) — stream works, no in-game control."
    fi
    echo
fi

# ── 4. Write .env ────────────────────────────────────────────────────
set_env VNC_BACKEND "$backend"
set_env RESOLUTION "$resolution"
set_env VNC_PASSWORD "$password"
set_env INSTANCE_NAME "$instance_name"
# Pin the compose project name so EVERY `docker compose` in this dir (setup's
# run and later manual ones) uses the same project → same namespaced volume,
# instead of defaulting to the directory name. Keeps each instance's data put.
set_env COMPOSE_PROJECT_NAME "$instance_name"
set_env VNC_PORT "$vnc_port"
set_env MONITOR_PORT "$monitor_port"
set_env AUDIO_PORT "$audio_port"
set_env AUDIO_WS_PORT "$audio_ws_port"
set_env SUNSHINE_PORT "$sunshine_port"
set_env SIGNAL_PORT "$signal_port"
# Arch-specific build target + emulator. On x86_64 we clear EMULATOR (VirtualGL
# path) and use the default Dockerfile/platform; on aarch64 we select the FEX
# image. webrtc carries its own Dockerfile via the override (set below), so don't
# override DOCKERFILE for it here.
if [ "$is_arm" = 1 ]; then
    set_env DOCKERFILE "Dockerfile.arm64"
    set_env PLATFORM "linux/arm64"
    set_env EMULATOR "fex"
else
    set_env DOCKERFILE "Dockerfile"
    set_env PLATFORM "linux/amd64"
    set_env EMULATOR ""
fi
bold "Wrote $ENV_FILE (VNC_BACKEND=$backend, INSTANCE_NAME=$instance_name, web port $vnc_port, arch=$arch)"

# ── 5. Generate docker-compose.override.yml ──────────────────────────
kids=()
if [ "$has_nvidia" = 1 ]; then
    kids+=("    deploy:")
    kids+=("      resources:")
    kids+=("        reservations:")
    kids+=("          devices:")
    kids+=("            - driver: nvidia")
    kids+=("              count: 1")
    kids+=("              capabilities: [gpu]")
fi
# Sunshine's port block is host-specific (depends on the per-instance base port)
# and compose can't do arithmetic, so emit it here. Moonlight derives all ports
# as fixed offsets from the base, so we must publish the whole [-5, +21] range.
# Only for VIDEO-ONLY sunshine: full-input uses network_mode: host (below),
# where published ports are ignored (Sunshine binds host ports directly).
if [ "$backend" = sunshine ] && [ "$sunshine_uinput" = 0 ]; then
    sp="$sunshine_port"
    kids+=("    ports:")
    kids+=("      - \"$((sp - 5)):$((sp - 5))/tcp\"")   # HTTPS
    kids+=("      - \"$sp:$sp/tcp\"")                    # HTTP
    kids+=("      - \"$((sp + 1)):$((sp + 1))/tcp\"")    # Web UI (pairing/creds)
    kids+=("      - \"$((sp + 21)):$((sp + 21))/tcp\"")  # RTSP
    kids+=("      - \"$((sp + 9)):$((sp + 9))/udp\"")    # Video
    kids+=("      - \"$((sp + 10)):$((sp + 10))/udp\"")  # Control
    kids+=("      - \"$((sp + 11)):$((sp + 11))/udp\"")  # Audio
    kids+=("      - \"$((sp + 13)):$((sp + 13))/udp\"")  # Mic
fi
dev_lines=()
[ "$has_dri" = 1 ] && dev_lines+=("      - /dev/dri:/dev/dri")
# ARM64 (Radxa O6/O6N): the Mali GPU is reached through /dev/mali0 (a char
# device, NOT a /dev/dri render node — those are display controllers). Pass it so
# the emulated game's GL/Vulkan thunks reach the native driver. video/render
# group membership is added below (same as x86).
[ "$is_arm" = 1 ] && [ "$has_mali" = 1 ] && dev_lines+=("      - /dev/mali0:/dev/mali0")
# Only pass /dev/uinput when explicitly allowed (headless host, or the user
# accepted the desktop-hijack risk). Video-only test mode omits it entirely.
if [ "$backend" = sunshine ] && [ "$sunshine_uinput" = 1 ]; then
    dev_lines+=("      - /dev/uinput:/dev/uinput")
    # /dev/net/tun lets `pasta` give the Ankama launcher a private netns when
    # ZAAP_ISOLATE=1 (multi-instance: keeps each launcher's hardcoded Zaap IPC
    # ports 26116/26117 from colliding under network_mode: host). Harmless when
    # ZAAP_ISOLATE is off.
    [ -e /dev/net/tun ] && dev_lines+=("      - /dev/net/tun:/dev/net/tun")
fi
if [ "${#dev_lines[@]}" -gt 0 ]; then
    kids+=("    devices:")
    kids+=("${dev_lines[@]}")
fi
gid_lines=()
[ -n "$video_gid" ]  && gid_lines+=("      - \"$video_gid\"")
[ -n "$render_gid" ] && gid_lines+=("      - \"$render_gid\"")
if [ "$backend" = sunshine ] && [ "$sunshine_uinput" = 1 ] && [ -n "$input_gid" ]; then
    gid_lines+=("      - \"$input_gid\"")
fi
if [ "${#gid_lines[@]}" -gt 0 ]; then
    kids+=("    group_add:")
    kids+=("${gid_lines[@]}")
fi

# Sunshine full input: getting Moonlight input to the game needs the whole
# chain — Sunshine creates virtual devices via /dev/uinput; the kernel makes
# evdev nodes; the container's Xorg must hot-plug them (libinput). Two
# requirements that aren't obvious:
#   - network_mode: host — kernel udev uevents are delivered per network
#     namespace, so a bridged container's Xorg/udev NEVER see the hot-plug. Host
#     netns is the only reliable way; published ports are then ignored (Sunshine
#     binds host ports directly via SUNSHINE_PORT).
#   - bind /dev/input + allow char major 13 so the container can read the nodes.
# ⚠ This exposes the HOST's real input devices and lets input hijack the host —
#   headless host only (or accept the desktop hijack while testing).
if [ "$backend" = sunshine ] && [ "$sunshine_uinput" = 1 ]; then
    kids+=("    network_mode: host")
    kids+=("    volumes:")
    kids+=("      - /dev/input:/dev/input")
    kids+=("    device_cgroup_rules:")
    kids+=("      - 'c 13:* rmw'")
    # NET_ADMIN lets `pasta` set up the launcher's private netns/tap when
    # ZAAP_ISOLATE=1 (multi-instance). Appended to the committed caps; unused
    # when ZAAP_ISOLATE is off.
    kids+=("    cap_add:")
    kids+=("      - NET_ADMIN")
fi

# WebRTC backend = its OWN image (backends/webrtc/Dockerfile): GPU-native
# gst-wayland-display (headless Smithay) + Xwayland + webrtcsink, wholly separate
# from the debian image the other backends share. Point compose at that Dockerfile
# + a distinct image tag, and publish the signalling WebSocket port (the web UI
# rides the normal VNC_PORT). /dev/dri + render/video groups are emitted above.
#
# network_mode: host — this is the media path PROVEN to deliver video to a
# same-host browser. (Bridged gives one clean 172.x candidate and raw UDP reaches
# it, but in practice the browser's WebRTC media did NOT establish reliably; host
# net works.) Downside: host net exposes every host interface, so webrtcsink also
# advertises IPv6/Tailscale/link-local ICE candidates the browser tries first —
# ICE can take a few seconds before falling back to the working one. Input-safe
# (webrtcsink never touches /dev/uinput). Published ports are ignored under host
# net; Sunshine-style — the server binds VNC_PORT/SIGNAL_PORT on the host directly.
if [ "$backend" = webrtc ]; then
    kids+=("    build:")
    kids+=("      context: .")
    kids+=("      dockerfile: backends/webrtc/Dockerfile")
    kids+=("    image: ${instance_name}-webrtc")
    kids+=("    environment:")
    kids+=("      - SIGNAL_PORT=$signal_port")
    kids+=("    network_mode: host")
fi

{
    echo "# Generated by setup.sh — host-specific. Not meant to be committed."
    echo "services:"
    if [ "${#kids[@]}" -eq 0 ]; then
        echo "  dofus: {}  # no GPU/uinput detected — software rendering"
    else
        echo "  dofus:"
        printf '%s\n' "${kids[@]}"
    fi
} > "$OVERRIDE_FILE"
bold "Wrote $OVERRIDE_FILE"
echo

# ── 6. Build & run ───────────────────────────────────────────────────
run="$(ask "Build and start now? (y/N)" "N")"
case "$run" in
    [yY]*)
        echo
        docker compose up -d --build
        echo
        bold "Done."
        if [ "$backend" = sunshine ]; then
            info "Connect with Moonlight (base port $sunshine_port); pair at https://<host>:$((sunshine_port + 1))"
            if [ "$sunshine_uinput" = 1 ]; then
                info "FULL input mode — only safe on a headless host."
            else
                info "VIDEO-ONLY mode — stream works for testing; no in-game control."
                info "For input, run on a headless host and re-run setup."
            fi
        elif [ "$backend" = webrtc ]; then
            info "Open http://localhost:$vnc_port in Chrome (user: dofus) — Firefox H.264 decode stutters."
            info "Signalling on :$signal_port. First build is long (compiles Rust GStreamer plugins)."
        else
            info "Open http://localhost:$vnc_port"
        fi
        ;;
    *)
        info "Skipped. Start later with: docker compose up -d --build"
        ;;
esac
