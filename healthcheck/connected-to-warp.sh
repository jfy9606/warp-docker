#!/bin/bash
set -euo pipefail

WARP_MODE="${WARP_MODE:-proxy}"
SOCKS_PORT="${SOCKS_PORT:-1080}"

if [[ "$WARP_MODE" == "proxy" ]]; then
    curl -fsS --max-time 10 --socks5-hostname "127.0.0.1:$SOCKS_PORT" \
      "https://cloudflare.com/cdn-cgi/trace" | grep -qE "warp=(plus|on)"
else
    curl -fsS --max-time 10 "https://cloudflare.com/cdn-cgi/trace" | grep -qE "warp=(plus|on)"
fi
