#!/usr/bin/env bash
#
# Interactive setup for the Dofus container.
#
# - Lets you pick a streaming backend (read from backends/registry/*.env).
# - Asks a few key options (resolution, password).
# - Auto-detects host GPU devices / group GIDs / uinput.
# - Writes .env and a host-specific docker-compose.override.yml, keeping
#   docker-compose.yml a pure, committable template.
#
# Re-run any time to change the backend or settings.

cd "$(dirname "$0")" || exit 1

REGISTRY_DIR="backends/registry"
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

if [ ! -d "$REGISTRY_DIR" ]; then
    echo "ERROR: $REGISTRY_DIR not found. Run this from the project root." >&2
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
for f in "$REGISTRY_DIR"/*.env; do
    [ -f "$f" ] || continue
    name="$(basename "$f" .env)"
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

# ── 2. Common options ────────────────────────────────────────────────
bold "2) Options:"
resolution="$(ask "Resolution (WxH)" "$(get_env RESOLUTION)")"
[ -z "$resolution" ] && resolution="1280x720"
password="$(ask "VNC password (browser backends, min 6 chars)" "$(get_env VNC_PASSWORD)")"
[ -z "$password" ] && password="dofus123"
echo

# ── 3. Host GPU / device detection ───────────────────────────────────
bold "3) Detecting host GPU / devices:"
has_dri=0;   [ -e /dev/dri ] && has_dri=1
has_uinput=0; [ -e /dev/uinput ] && has_uinput=1
has_nvidia=0; { command -v nvidia-smi >/dev/null 2>&1 || [ -e /dev/nvidia0 ]; } && has_nvidia=1
video_gid="$(getent group video 2>/dev/null | cut -d: -f3)"
render_gid="$(getent group render 2>/dev/null | cut -d: -f3)"
input_gid="$(getent group input 2>/dev/null | cut -d: -f3)"

info "DRI (/dev/dri):     $([ $has_dri = 1 ] && echo yes || echo no)"
info "NVIDIA:             $([ $has_nvidia = 1 ] && echo yes || echo no)"
info "uinput (/dev/uinput): $([ $has_uinput = 1 ] && echo yes || echo 'no (run: sudo modprobe uinput)')"
info "video GID: ${video_gid:-none}   render GID: ${render_gid:-none}   input GID: ${input_gid:-none}"
echo

if [ "$backend" = sunshine ] && [ "$has_uinput" = 0 ]; then
    echo "  ⚠ Sunshine needs /dev/uinput for keyboard/mouse input. Run 'sudo modprobe uinput'"
    echo "    (and 'echo uinput | sudo tee /etc/modules-load.d/uinput.conf' to persist), then re-run setup."
    echo
fi

# ── 4. Write .env ────────────────────────────────────────────────────
set_env VNC_BACKEND "$backend"
set_env RESOLUTION "$resolution"
set_env VNC_PASSWORD "$password"
bold "Wrote $ENV_FILE (VNC_BACKEND=$backend, RESOLUTION=$resolution)"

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
dev_lines=()
[ "$has_dri" = 1 ] && dev_lines+=("      - /dev/dri:/dev/dri")
if [ "$backend" = sunshine ] && [ "$has_uinput" = 1 ]; then
    dev_lines+=("      - /dev/uinput:/dev/uinput")
fi
if [ "${#dev_lines[@]}" -gt 0 ]; then
    kids+=("    devices:")
    kids+=("${dev_lines[@]}")
fi
gid_lines=()
[ -n "$video_gid" ]  && gid_lines+=("      - \"$video_gid\"")
[ -n "$render_gid" ] && gid_lines+=("      - \"$render_gid\"")
if [ "$backend" = sunshine ] && [ -n "$input_gid" ]; then
    gid_lines+=("      - \"$input_gid\"")
fi
if [ "${#gid_lines[@]}" -gt 0 ]; then
    kids+=("    group_add:")
    kids+=("${gid_lines[@]}")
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
            info "Connect with Moonlight; pair at https://<host>:47990"
        else
            info "Open http://localhost:$(get_env VNC_PORT 2>/dev/null || echo 8080)"
        fi
        ;;
    *)
        info "Skipped. Start later with: docker compose up -d --build"
        ;;
esac
