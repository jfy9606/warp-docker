#!/bin/bash
set -euo pipefail

PROFILE_DIR="${XRAY_PROFILE_DIR:-/profiles}"
CONFIG_FILE="${XRAY_CONFIG_FILE:-/etc/xray/config.json}"
SOCKS_BASE_PORT="${XRAY_SOCKS_BASE_PORT:-1080}"
SOCKS_LISTEN="${XRAY_SOCKS_LISTEN:-127.0.0.1}"
MASQUE_ALPN="${XRAY_MASQUE_ALPN:-h2}"
TUN_ENABLED="${XRAY_TUN_ENABLED:-0}"
TUN_PROFILE="${XRAY_TUN_PROFILE:-}"

if [[ "$MASQUE_ALPN" != "h2" && "$MASQUE_ALPN" != "h3" ]]; then
    echo "[FATAL] XRAY_MASQUE_ALPN must be h2 or h3." >&2
    exit 1
fi

mkdir -p "$PROFILE_DIR/wireguard" "$PROFILE_DIR/masque" "$(dirname "$CONFIG_FILE")"

mapfile -t profiles < <(
    {
        find "$PROFILE_DIR/wireguard" -maxdepth 1 -type f -name '*.conf' -print 2>/dev/null
        find "$PROFILE_DIR/masque" -maxdepth 1 -type f -name '*.json' -print 2>/dev/null
    } | sort
)

if (( ${#profiles[@]} == 0 )); then
    cat >&2 <<EOF
[FATAL] No Cloudflare profiles found.

WireGuard: put wgcf-generated *.conf files in $PROFILE_DIR/wireguard/
MASQUE:    put usque-generated *.json files in $PROFILE_DIR/masque/

See docs/xray-warp-profiles.md for registration and import commands.
EOF
    exit 1
fi

outbounds='[]'
inbounds='[]'
rules='[]'
tags=()
port="$SOCKS_BASE_PORT"

trim_values() {
    sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | sed '/^$/d'
}

ini_values() {
    local file="$1" wanted_section="$2" wanted_key="$3"
    awk -F= -v wanted_section="$wanted_section" -v wanted_key="$wanted_key" '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
      /^\[[^]]+\]/ { section=$0; gsub(/[\[\]]/, "", section); section=trim(section); next }
      {
        line=$0
        sub(/[;#].*$/, "", line)
        pos=index(line, "=")
        if (!pos) next
        key=trim(substr(line, 1, pos-1))
        value=trim(substr(line, pos+1))
        if (section == wanted_section && key == wanted_key && value != "") print value
      }
    ' "$file"
}

for file in "${profiles[@]}"; do
    filename="${file##*/}"
    extension="${filename##*.}"
    basename="${filename%.*}"
    safe_name="$(printf '%s' "$basename" | sed 's/[^A-Za-z0-9_-]/-/g')"
    if [[ -z "$safe_name" ]]; then
        echo "[FATAL] Invalid profile filename: $filename" >&2
        exit 1
    fi

    if [[ "$extension" == "conf" ]]; then
        tag="wg-$safe_name"
        mapfile -t addresses < <(ini_values "$file" Interface Address | tr ',' '\n' | trim_values)
        mapfile -t allowed_ips < <(ini_values "$file" Peer AllowedIPs | tr ',' '\n' | trim_values)
        private_key="$(ini_values "$file" Interface PrivateKey | head -n 1)"
        public_key="$(ini_values "$file" Peer PublicKey | head -n 1)"
        endpoint="$(ini_values "$file" Peer Endpoint | head -n 1)"
        mtu="$(ini_values "$file" Interface MTU | head -n 1)"
        keepalive="$(ini_values "$file" Peer PersistentKeepalive | head -n 1)"

        if [[ -z "$private_key" || -z "$public_key" || -z "$endpoint" || ${#addresses[@]} -eq 0 ]]; then
            echo "[FATAL] Incomplete wgcf profile: $file" >&2
            exit 1
        fi
        if (( ${#allowed_ips[@]} == 0 )); then allowed_ips=("0.0.0.0/0" "::/0"); fi
        mtu="${mtu:-1280}"
        keepalive="${keepalive:-25}"
        address_json="$(printf '%s\n' "${addresses[@]}" | jq -R . | jq -s .)"
        allowed_json="$(printf '%s\n' "${allowed_ips[@]}" | jq -R . | jq -s .)"
        outbound="$(jq -n \
          --arg tag "$tag" --arg secret "$private_key" --arg public "$public_key" \
          --arg endpoint "$endpoint" --argjson addresses "$address_json" \
          --argjson allowed "$allowed_json" --argjson mtu "$mtu" --argjson keepalive "$keepalive" '
          {
            tag:$tag,
            protocol:"wireguard",
            settings:{
              secretKey:$secret,
              address:$addresses,
              peers:[{publicKey:$public, endpoint:$endpoint, allowedIPs:$allowed, keepAlive:$keepalive}],
              mtu:$mtu,
              domainStrategy:"ForceIP",
              noKernelTun:true
            }
          }')"
    elif [[ "$extension" == "json" ]]; then
        tag="masque-$safe_name"
        if [[ "$MASQUE_ALPN" == "h2" ]]; then
            server_address="$(jq -r '.endpoint_h2_v4 // empty' "$file")"
            server_address="${server_address:-162.159.198.2}"
            public_key="$(jq -er '.endpoint_h2_pub_key | select(type=="string" and length>0)' "$file")" || {
                echo "[FATAL] HTTP/2 needs endpoint_h2_pub_key in $file; do not reuse the H3 endpoint pin." >&2
                exit 1
            }
        else
            server_address="$(jq -r '.endpoint_v4 // .endpoint_v6 // empty' "$file")"
            server_address="${server_address:-162.159.198.1}"
            public_key="$(jq -er '.endpoint_pub_key | select(type=="string" and length>0)' "$file")"
        fi
        private_key="$(jq -er '.private_key | select(type=="string" and length>0)' "$file")"
        ipv4="$(jq -r '.ipv4 // empty' "$file")"
        ipv6="$(jq -r '.ipv6 // empty' "$file")"
        addresses=()
        if [[ -n "$ipv4" ]]; then
            [[ "$ipv4" == */* ]] || ipv4="$ipv4/32"
            addresses+=("$ipv4")
        fi
        if [[ -n "$ipv6" ]]; then
            [[ "$ipv6" == */* ]] || ipv6="$ipv6/128"
            addresses+=("$ipv6")
        fi
        if (( ${#addresses[@]} == 0 )); then
            echo "[FATAL] usque profile has no ipv4/ipv6 address: $file" >&2
            exit 1
        fi
        address_json="$(printf '%s\n' "${addresses[@]}" | jq -R . | jq -s .)"
        outbound="$(jq -n \
          --arg tag "$tag" --arg server "$server_address" --arg private "$private_key" \
          --arg public "$public_key" --argjson addresses "$address_json" --arg alpn "$MASQUE_ALPN" '
          {
            tag:$tag,
            protocol:"masque",
            settings:{address:$server,port:443},
            streamSettings:{
              method:"masque",
              security:"tls",
              tlsSettings:{
                serverName:"consumer-masque.cloudflareclient.com",
                alpn:[$alpn]
              },
              masqueSettings:{
                warp:{
                  privateKey:$private,
                  publicKey:$public,
                  address:$addresses
                }
              }
            }
          }')"
    else
        echo "[FATAL] Unsupported profile extension: $file" >&2
        exit 1
    fi

    if [[ " ${tags[*]} " == *" $tag "* ]]; then
        echo "[FATAL] Duplicate profile name: $tag" >&2
        exit 1
    fi
    tags+=("$tag")
    outbounds="$(jq -c --argjson item "$outbound" '. + [$item]' <<<"$outbounds")"

    inbound_tag="socks-$safe_name"
    inbound="$(jq -n --arg tag "$inbound_tag" --arg listen "$SOCKS_LISTEN" --argjson port "$port" '
      {tag:$tag,listen:$listen,port:$port,protocol:"socks",settings:{auth:"noauth",udp:true,ip:"127.0.0.1"}}')"
    inbounds="$(jq -c --argjson item "$inbound" '. + [$item]' <<<"$inbounds")"
    rule="$(jq -n --arg inbound "$inbound_tag" --arg outbound "$tag" '
      {type:"field",inboundTag:[$inbound],outboundTag:$outbound}')"
    rules="$(jq -c --argjson item "$rule" '. + [$item]' <<<"$rules")"

    echo "[xray] Imported $file -> SOCKS5 $SOCKS_LISTEN:$port ($tag)"
    port=$((port + 1))
done

if [[ "$TUN_ENABLED" == "1" ]]; then
    if [[ -z "$TUN_PROFILE" ]]; then TUN_PROFILE="${tags[0]}"; fi
    if [[ " ${tags[*]} " != *" $TUN_PROFILE "* ]]; then
        echo "[FATAL] XRAY_TUN_PROFILE '$TUN_PROFILE' does not match an imported profile tag." >&2
        echo "[INFO] Available tags: ${tags[*]}" >&2
        exit 1
    fi
    tun_inbound="$(jq -n '
      {
        tag:"tun-in",
        protocol:"tun",
        settings:{
          name:"warp0",
          mtu:1280,
          gateway:["10.88.0.1/30","fdfe:dcba:9876::1/126"],
          dns:["1.1.1.1","2606:4700:4700::1111"],
          autoSystemRoutingTable:["0.0.0.0/0","::/0"],
          autoOutboundsInterface:"auto"
        }
      }')"
    inbounds="$(jq -c --argjson item "$tun_inbound" '. + [$item]' <<<"$inbounds")"
    tun_rule="$(jq -n --arg outbound "$TUN_PROFILE" '{type:"field",inboundTag:["tun-in"],outboundTag:$outbound}')"
    rules="$(jq -c --argjson item "$tun_rule" '. + [$item]' <<<"$rules")"
    echo "[xray] TUN enabled -> $TUN_PROFILE"
fi

outbounds="$(jq -c '. + [{tag:"direct",protocol:"freedom"}]' <<<"$outbounds")"
config="$(jq -n --argjson inbounds "$inbounds" --argjson outbounds "$outbounds" --argjson rules "$rules" '
  {
    log:{loglevel:"warning"},
    inbounds:$inbounds,
    outbounds:$outbounds,
    routing:{domainStrategy:"IPIfNonMatch",rules:$rules}
  }')"

tmp_file="$CONFIG_FILE.tmp.$$"
printf '%s\n' "$config" | jq . > "$tmp_file"
chmod 0600 "$tmp_file"
mv "$tmp_file" "$CONFIG_FILE"
echo "[xray] Wrote $CONFIG_FILE with ${#profiles[@]} SOCKS5 profile(s)."
