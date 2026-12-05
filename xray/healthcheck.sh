#!/bin/bash
set -euo pipefail

NETWORK_MODE="${XRAY_NETWORK_MODE:-socks5}"
port="${XRAY_SOCKS_BASE_PORT:-1080}"

if [[ "$NETWORK_MODE" == "gateway" ]]; then
    curl -fsS --max-time 10 https://cloudflare.com/cdn-cgi/trace \
      | grep -qE '^warp=(plus|on)$'
else
    curl -fsS --max-time 10 --socks5-hostname "127.0.0.1:$port" \
      https://cloudflare.com/cdn-cgi/trace | grep -qE '^warp=(plus|on)$'
fi
