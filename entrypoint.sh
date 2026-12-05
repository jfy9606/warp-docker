#!/bin/bash
set -euo pipefail

WARP_MODE="${WARP_MODE:-proxy}"
WARP_SLEEP="${WARP_SLEEP:-2}"
WARP_PROXY_PORT="${WARP_PROXY_PORT:-40000}"
SOCKS_PORT="${SOCKS_PORT:-1080}"

if [[ "$WARP_MODE" != "proxy" && "$WARP_MODE" != "warp" ]]; then
    echo "[FATAL] WARP_MODE must be 'proxy' or 'warp' (got: $WARP_MODE)" >&2
    exit 1
fi

if [[ -n "${WARP_ENABLE_NAT:-}" && "$WARP_MODE" == "proxy" ]]; then
    echo "[FATAL] WARP_ENABLE_NAT requires WARP_MODE=warp; local proxy mode only proxies selected applications." >&2
    exit 1
fi

# The official daemon needs a TUN device even in local proxy mode on some
# supported Linux configurations. Honor a host-provided device when present.
if [[ ! -e /dev/net/tun ]]; then
    sudo mkdir -p /dev/net
    sudo mknod /dev/net/tun c 10 200
    sudo chmod 600 /dev/net/tun
fi

sudo mkdir -p /run/dbus
if [[ -f /run/dbus/pid ]]; then sudo rm /run/dbus/pid; fi
sudo dbus-daemon --config-file=/usr/share/dbus-1/system.conf

sudo warp-svc --accept-tos &
sleep "$WARP_SLEEP"

if [[ ! -f /var/lib/cloudflare-warp/reg.json ]]; then
    if [[ ! -f /var/lib/cloudflare-warp/mdm.xml || -n "${REGISTER_WHEN_MDM_EXISTS:-}" ]]; then
        warp-cli --accept-tos registration new
        if [[ -n "${WARP_LICENSE_KEY:-}" ]]; then
            warp-cli --accept-tos registration license "$WARP_LICENSE_KEY"
        fi
    fi
else
    echo "[WARP] Existing registration found."
fi

# MASQUE is required for Cloudflare's Local Proxy mode.
if ! warp-cli --accept-tos tunnel protocol set MASQUE; then
    if [[ "$WARP_MODE" == "proxy" ]]; then
        echo "[FATAL] Local Proxy mode requires the MASQUE tunnel protocol." >&2
        exit 1
    fi
    echo "[WARN] Could not set MASQUE; continuing with the configured tunnel protocol."
fi

if [[ "$WARP_MODE" == "proxy" ]]; then
    echo "[WARP] Enabling official-client Local Proxy on 127.0.0.1:$WARP_PROXY_PORT"
    warp-cli --accept-tos mode proxy
    warp-cli --accept-tos proxy port "$WARP_PROXY_PORT"
else
    echo "[WARP] Enabling full-device WARP mode."
    warp-cli --accept-tos mode warp
fi

if [[ -z "${DEBUG_ENABLE_QLOG:-}" ]]; then
    warp-cli --accept-tos debug qlog disable || true
else
    warp-cli --accept-tos debug qlog enable || true
fi

warp-cli --accept-tos connect
sleep "$WARP_SLEEP"

if [[ -n "${WARP_ENABLE_NAT:-}" ]]; then
    echo "[NAT] Enabling forwarding and nftables masquerade rules."
    sudo nft add table ip nat 2>/dev/null || true
    sudo nft add chain ip nat WARP_NAT '{ type nat hook postrouting priority 100; }' 2>/dev/null || true
    sudo nft add rule ip nat WARP_NAT oifname "CloudflareWARP" masquerade 2>/dev/null || true
    sudo nft add table ip mangle 2>/dev/null || true
    sudo nft add chain ip mangle forward '{ type filter hook forward priority mangle; }' 2>/dev/null || true
    sudo nft add rule ip mangle forward tcp flags syn tcp option maxseg size set rt mtu 2>/dev/null || true
    sudo nft add table ip6 nat 2>/dev/null || true
    sudo nft add chain ip6 nat WARP_NAT '{ type nat hook postrouting priority 100; }' 2>/dev/null || true
    sudo nft add rule ip6 nat WARP_NAT oifname "CloudflareWARP" masquerade 2>/dev/null || true
    sudo nft add table ip6 mangle 2>/dev/null || true
    sudo nft add chain ip6 mangle forward '{ type filter hook forward priority mangle; }' 2>/dev/null || true
    sudo nft add rule ip6 mangle forward tcp flags syn tcp option maxseg size set rt mtu 2>/dev/null || true
fi

if [[ -n "${WARP_IP_ROTATE_INTERVAL:-}" ]]; then
    echo "[IP Rotation] Enabled: every $WARP_IP_ROTATE_INTERVAL"
    (
        while true; do
            sleep "$WARP_IP_ROTATE_INTERVAL"
            /rotate-ip.sh || echo "[IP Rotation] Rotation failed; retrying next cycle."
        done
    ) &
fi

if [[ -n "${GOST_ARGS:-}" ]]; then
    # Explicit GOST_ARGS keeps the existing advanced/custom configuration path.
    # Intentional word splitting: GOST_ARGS is a command-line argument string.
    # shellcheck disable=SC2206
    gost_args=( $GOST_ARGS )
elif [[ "$WARP_MODE" == "proxy" ]]; then
    gost_args=( -L ":$SOCKS_PORT" "-F=127.0.0.1:$WARP_PROXY_PORT" )
else
    gost_args=( -L ":$SOCKS_PORT" )
fi

echo "[GOST] Starting listener on port $SOCKS_PORT (WARP_MODE=$WARP_MODE)"
exec gost "${gost_args[@]}"
