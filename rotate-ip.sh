#!/bin/bash
set -euo pipefail

# Re-register the official WARP client to request a new egress identity.
WARP_MODE="${WARP_MODE:-socks5}"
SOCKS_PORT="${SOCKS_PORT:-1080}"
GOST_ENABLE="${GOST_ENABLE:-1}"
WARP_SLEEP="${WARP_SLEEP:-2}"
WARP_LICENSE_KEY="${WARP_LICENSE_KEY:-}"
REGISTER_WHEN_MDM_EXISTS="${REGISTER_WHEN_MDM_EXISTS:-}"

if [[ "$WARP_MODE" == "proxy" ]]; then WARP_MODE="socks5"; fi

echo "[IP Rotation] Starting rotation..."

if [[ -f /var/lib/cloudflare-warp/mdm.xml && -z "$REGISTER_WHEN_MDM_EXISTS" ]]; then
    echo "[IP Rotation] mdm.xml found (Zero Trust), reconnecting without deleting registration."
    warp-cli --accept-tos disconnect || true
    sleep "$WARP_SLEEP"
    warp-cli --accept-tos connect
    echo "[IP Rotation] Reconnected."
    exit 0
fi

get_current_ip() {
    if [[ "$WARP_MODE" == "socks5" && "$GOST_ENABLE" == "1" ]]; then
        curl -fsS --max-time 10 --socks5-hostname "127.0.0.1:$SOCKS_PORT" \
            https://cloudflare.com/cdn-cgi/trace 2>/dev/null | awk -F= '/^ip=/{print $2}' || true
    else
        curl -fsS --max-time 10 https://cloudflare.com/cdn-cgi/trace 2>/dev/null \
            | awk -F= '/^ip=/{print $2}' || true
    fi
}

old_ip="$(get_current_ip)"
warp-cli --accept-tos disconnect
warp-cli --accept-tos registration delete || true
rm -f /var/lib/cloudflare-warp/reg.json

if ! warp-cli --accept-tos registration new; then
    echo "[IP Rotation] Registration failed; deleting old registration and retrying."
    warp-cli --accept-tos registration delete || true
    warp-cli --accept-tos registration new
fi

if [[ -n "$WARP_LICENSE_KEY" ]]; then
    warp-cli --accept-tos registration license "$WARP_LICENSE_KEY" \
        || echo "[IP Rotation] [WARN] Failed to re-apply the license key; continuing with free WARP."
fi

warp-cli --accept-tos tunnel protocol set MASQUE \
    || echo "[IP Rotation] [WARN] Cloudflare policy enforced the tunnel protocol."
warp-cli --accept-tos mode warp

if ! warp-cli --accept-tos connect; then
    echo "[IP Rotation] Connect failed; retrying."
    sleep "$WARP_SLEEP"
    warp-cli --accept-tos connect
fi
sleep "$WARP_SLEEP"

new_ip="$(get_current_ip)"
echo "[IP Rotation] Done. IP changed from '$old_ip' to '$new_ip'."
