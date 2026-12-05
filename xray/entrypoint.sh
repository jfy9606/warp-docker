#!/bin/bash
set -euo pipefail
/usr/local/bin/render-config.sh
xray run -test -c "$XRAY_CONFIG_FILE"
echo "[xray] Starting Xray with imported Cloudflare WARP profiles."
exec xray run -c "$XRAY_CONFIG_FILE"
