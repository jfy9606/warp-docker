#!/bin/bash
set -euo pipefail
port="${XRAY_SOCKS_BASE_PORT:-1080}"
curl -fsS --max-time 10 --socks5-hostname "127.0.0.1:$port" \
  "https://cloudflare.com/cdn-cgi/trace" | grep -qE '^warp=(plus|on)$'
