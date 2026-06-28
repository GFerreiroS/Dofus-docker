#!/bin/bash
set -e

ENABLE_GPU="${ENABLE_GPU:-auto}"

echo "[gpu-setup] ENABLE_GPU=${ENABLE_GPU}"

# ── Determinar si se debe habilitar GPU ──────────────────────────────
USE_GPU=false
if [ "${ENABLE_GPU}" == "true" ]; then
    USE_GPU=true
    echo "[gpu-setup] GPU forced enabled"
elif [ "${ENABLE_GPU}" == "auto" ]; then
    if [ -c /dev/dri/renderD128 ] || [ -c /dev/dri/card0 ]; then
        USE_GPU=true
        echo "[gpu-setup] Detected DRI device, GPU acceleration available"
    else
        echo "[gpu-setup] No DRI device detected, using CPU rendering"
    fi
else
    echo "[gpu-setup] GPU disabled, using CPU rendering"
fi

# ── Información de dispositivos DRI disponibles ──────────────────────
if [ -d /dev/dri ]; then
    echo "[gpu-setup] DRI devices:"
    ls -l /dev/dri/ 2>/dev/null || true
fi

# ── Verificar permisos del usuario actual sobre el dispositivo ───────
if [ "${USE_GPU}" == "true" ] && [ -c /dev/dri/renderD128 ]; then
    if ! test -r /dev/dri/renderD128; then
        echo "[gpu-setup] WARNING: current user cannot read /dev/dri/renderD128"
        echo "[gpu-setup] Add the container user to the host's video/render group (docker compose group_add)"
    else
        echo "[gpu-setup] Current user can access /dev/dri/renderD128"
    fi
fi

# ── Exportar estado para otros scripts ───────────────────────────────
export GPU_AVAILABLE="${USE_GPU}"
