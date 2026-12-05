#!/bin/bash
set -euo pipefail

WARP_MODE="${WARP_MODE:-socks5}"
WARP_SLEEP="${WARP_SLEEP:-2}"
SOCKS_PORT="${SOCKS_PORT:-1080}"
GOST_ENABLE="${GOST_ENABLE:-1}"
GOST_LISTEN_ADDR="${GOST_LISTEN_ADDR:-0.0.0.0}"
WARP_LAN_INTERFACE="${WARP_LAN_INTERFACE:-eth0}"

# "proxy" is retained as a backwards-compatible alias. This is an application
# mode, not Cloudflare's desktop-only "Local Proxy" mode.
if [[ "$WARP_MODE" == "proxy" ]]; then
    WARP_MODE="socks5"
fi

case "$WARP_MODE" in
    socks5|gateway) ;;
    *)
        echo "[FATAL] WARP_MODE must be 'socks5' or 'gateway'." >&2
        exit 1
        ;;
esac

if [[ ! "$SOCKS_PORT" =~ ^[0-9]+$ ]] || (( SOCKS_PORT < 1 || SOCKS_PORT > 65535 )); then
    echo "[FATAL] SOCKS_PORT must be between 1 and 65535." >&2
    exit 1
fi

if [[ "$GOST_ENABLE" != "0" && "$GOST_ENABLE" != "1" ]]; then
    echo "[FATAL] GOST_ENABLE must be 0 or 1." >&2
    exit 1
fi

if [[ "$WARP_MODE" == "socks5" && "$GOST_ENABLE" != "1" ]]; then
    echo "[FATAL] SOCKS5 mode requires GOST_ENABLE=1." >&2
    exit 1
fi

if [[ "$WARP_MODE" == "gateway" && -z "${WARP_ENABLE_NAT:-}" ]]; then
    WARP_ENABLE_NAT=1
fi

# Create a TUN device when the runtime has not passed one through.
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

warp-cli --accept-tos tunnel protocol set MASQUE \
    || echo "[WARN] Cloudflare policy prevented changing the tunnel protocol; keeping the enforced protocol."

# Cloudflare's Linux client runs full-device WARP mode. In SOCKS5 mode GOST
# provides the client-facing proxy; in gateway mode the WARP TUN interface
# forwards routed LAN traffic from this container's macvlan address.
warp-cli --accept-tos mode warp
warp-cli --accept-tos connect
sleep "$WARP_SLEEP"

if [[ -z "${DEBUG_ENABLE_QLOG:-}" ]]; then
    warp-cli --accept-tos debug qlog disable || true
else
    warp-cli --accept-tos debug qlog enable || true
fi

ensure_nft_table() {
    local family="$1" table="$2"
    sudo nft list table "$family" "$table" >/dev/null 2>&1 || sudo nft add table "$family" "$table"
}

ensure_nft_chain() {
    local family="$1" table="$2" chain="$3" definition="$4"
    sudo nft list chain "$family" "$table" "$chain" >/dev/null 2>&1 \
        || sudo nft add chain "$family" "$table" "$chain" "$definition"
}

add_nft_rule_once() {
    local family="$1" table="$2" chain="$3" needle="$4"
    shift 4
    if ! sudo nft list chain "$family" "$table" "$chain" 2>/dev/null | grep -Fq -- "$needle"; then
        sudo nft add rule "$family" "$table" "$chain" "$@"
    fi
}

configure_warp_gateway() {
    echo "[GATEWAY] Enabling forwarding/NAT from $WARP_LAN_INTERFACE to CloudflareWARP."

    if ! command -v nft >/dev/null 2>&1 || ! command -v ip >/dev/null 2>&1; then
        echo "[FATAL] gateway mode requires nftables and iproute2." >&2
        return 1
    fi

    local attempt
    for attempt in {1..30}; do
        if ip link show dev CloudflareWARP >/dev/null 2>&1; then
            break
        fi
        sleep 1
    done
    if ! ip link show dev CloudflareWARP >/dev/null 2>&1; then
        echo "[FATAL] CloudflareWARP interface did not appear; cannot enable gateway NAT." >&2
        return 1
    fi
    if ! ip link show dev "$WARP_LAN_INTERFACE" >/dev/null 2>&1; then
        echo "[FATAL] LAN interface '$WARP_LAN_INTERFACE' was not found." >&2
        return 1
    fi

    ensure_nft_table ip warp_docker_nat
    ensure_nft_chain ip warp_docker_nat postrouting \
        '{ type nat hook postrouting priority srcnat; policy accept; }'
    add_nft_rule_once ip warp_docker_nat postrouting 'oifname "CloudflareWARP" masquerade' \
        oifname CloudflareWARP masquerade

    ensure_nft_table inet warp_docker_forward
    ensure_nft_chain inet warp_docker_forward forward \
        '{ type filter hook forward priority filter; policy accept; }'
    add_nft_rule_once inet warp_docker_forward forward 'ct state established,related accept' \
        ct state established,related accept
    add_nft_rule_once inet warp_docker_forward forward \
        "iifname \"$WARP_LAN_INTERFACE\" oifname \"CloudflareWARP\" accept" \
        iifname "$WARP_LAN_INTERFACE" oifname CloudflareWARP accept
    add_nft_rule_once inet warp_docker_forward forward \
        "iifname \"CloudflareWARP\" oifname \"$WARP_LAN_INTERFACE\" ct state established,related accept" \
        iifname CloudflareWARP oifname "$WARP_LAN_INTERFACE" ct state established,related accept
    add_nft_rule_once inet warp_docker_forward forward \
        'tcp flags syn tcp option maxseg size set rt mtu' \
        tcp flags syn tcp option maxseg size set rt mtu

    # IPv6 NAT is installed when the host kernel exposes the required nftables
    # NAT support. IPv4 gateway operation remains available without it.
    if ensure_nft_table ip6 warp_docker_nat 2>/dev/null; then
        ensure_nft_chain ip6 warp_docker_nat postrouting \
            '{ type nat hook postrouting priority srcnat; policy accept; }' 2>/dev/null || true
        add_nft_rule_once ip6 warp_docker_nat postrouting 'oifname "CloudflareWARP" masquerade' \
            oifname CloudflareWARP masquerade 2>/dev/null || true
    else
        echo "[WARN] IPv6 NAT is unavailable; IPv6 forwarding may not work."
    fi
}

if [[ -n "${WARP_ENABLE_NAT:-}" ]]; then
    configure_warp_gateway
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

if [[ "$GOST_ENABLE" == "1" ]]; then
    if [[ -n "${GOST_ARGS:-}" ]]; then
        # Intentional word splitting for the documented advanced argument string.
        # shellcheck disable=SC2206
        gost_args=( $GOST_ARGS )
    else
        gost_args=( -L "socks5://$GOST_LISTEN_ADDR:$SOCKS_PORT" )
    fi
    echo "[GOST] Starting SOCKS5 on $GOST_LISTEN_ADDR:$SOCKS_PORT."
    exec gost "${gost_args[@]}"
fi

echo "[GATEWAY] GOST is disabled; keeping the official WARP gateway service alive."
exec sleep infinity
