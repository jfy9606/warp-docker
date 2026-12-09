#!/bin/sh
# odhcp6c state-script adapter. odhcp6c passes: <interface> <state>.
# PREFIXES is inherited from odhcp6c and contains delegated PD prefixes.
set -eu

if [ "$#" -lt 2 ]; then
    echo "usage: $0 <interface> <state>" >&2
    exit 2
fi

case "$2" in
    bound|updated|rebound|unbound|stopped)
        exec python3 "$(dirname "$0")/ipv6-pd-hook.py" "$2"
        ;;
    *)
        exit 0
        ;;
esac
