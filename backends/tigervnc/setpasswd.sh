#!/bin/bash
set -e

PASSWORD="${1:-dofus123}"
PASSWD_FILE="${2:-/home/dofus/.vnc/passwd}"

mkdir -p "$(dirname "$PASSWD_FILE")"

# Truncate/pad password to exactly 8 bytes (VncAuth limit)
padded=$(printf '%s' "$PASSWORD" | head -c 8)
while [ "${#padded}" -lt 8 ]; do
    padded="${padded}$(printf '\0')"
done

# VncAuth uses a fixed DES key to encrypt the password file
FIXED_KEY="E84AD660F483A205"

printf '%s' "$padded" | openssl des-ecb -K "$FIXED_KEY" -nopad -nosalt -provider default -provider legacy -out "$PASSWD_FILE"
chmod 600 "$PASSWD_FILE"
