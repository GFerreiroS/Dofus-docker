#!/bin/bash
# Healthcheck básico: verifica que KasmVNC escucha en el puerto configurado.
# No requiere autenticación; con probar que el socket está abierto es suficiente.
set -e

VNC_PORT="${VNC_PORT:-8080}"

# ss o netstat; fallback a /proc/net/tcp
if command -v ss >/dev/null 2>&1; then
    ss -tln | grep -q ":${VNC_PORT} "
elif command -v netstat >/dev/null 2>&1; then
    netstat -tln | grep -q ":${VNC_PORT} "
else
    # Último recurso: probar con /dev/tcp
    timeout 5 bash -c "exec 3<>/dev/tcp/127.0.0.1/${VNC_PORT}" >/dev/null 2>&1
fi
