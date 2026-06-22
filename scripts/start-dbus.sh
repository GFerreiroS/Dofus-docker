#!/bin/bash
set -e

echo "[dbus] Cleaning up stale pid file..."
rm -f /run/dbus/pid

mkdir -p /run/dbus

echo "[dbus] Starting system bus..."
exec dbus-daemon --system --nofork
