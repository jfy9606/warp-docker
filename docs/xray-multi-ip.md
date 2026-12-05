# Xray WARP multi-profile mode

This mode uses **one Xray-core process for multiple imported WARP profiles**. Each profile creates its own outbound and SOCKS5 listener. Xray supports both Cloudflare WARP WireGuard and the native Cloudflare MASQUE outbound; sing-box is not required.

Supported profile sources:

- **WireGuard:** wgcf generates a standard WireGuard profile. The importer maps its key, interface addresses, peer key, endpoint, allowed IPs and MTU into Xray's native wireguard outbound.
- **MASQUE:** usque register creates a MASQUE device configuration. The importer maps its P-256 private key, Cloudflare edge public key and assigned IPv4/IPv6 addresses into Xray's native masque outbound.

## Quick start

Read [Xray WARP profile setup](xray-warp-profiles.md) for registration and import commands. Profiles are mounted from ./profiles-xray and should never be committed to Git.

~~~bash
cp .env.example .env
docker compose -f docker-compose.xray.yml build
# Create one or more WGCF / Usque profiles as described in docs/xray-warp-profiles.md.
docker compose -f docker-compose.xray.yml up -d
~~~

The renderer scans:

- profiles-xray/wireguard/*.conf
- profiles-xray/masque/*.json

Files are sorted by path. Each file gets a unique outbound and a SOCKS5 listener starting at XRAY_SOCKS_BASE_PORT (default 1080). The container logs the profile tag and assigned port. Profile tags are wg-<filename> and masque-<filename>.

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

## MASQUE details

The default MASQUE transport is HTTP/2 over TLS (XRAY_MASQUE_ALPN=h2) to Cloudflare's HTTP/2 edge. This is the conservative default for networks where UDP/QUIC is restricted. h3 can be selected, but the selected endpoint certificate must match the public key in the Usque profile; verify this against the exact endpoint before using it.

WireGuard and MASQUE use different device key types. WGCF's Curve25519 key is for WireGuard only. Usque's P-256 ECDSA key is for MASQUE only; the keys cannot be interchanged.

## Optional TUN mode

To route host traffic through one selected Xray profile, use the separate override:

~~~bash
docker compose -f docker-compose.xray.yml -f docker-compose.xray-tun.yml up -d --build
~~~

The overlay grants NET_ADMIN, passes /dev/net/tun and enables Xray's TUN inbound with automatic default routes. Choose a profile with XRAY_TUN_PROFILE in .env, for example XRAY_TUN_PROFILE=masque-home or XRAY_TUN_PROFILE=wg-home (the prefix is part of the tag). If omitted, the first profile in sorted path order is selected.

**Warning:** TUN mode changes the host's routing table because the container uses host networking. Enable it only when you intend to route host traffic through WARP. The default Xray SOCKS-only mode does not receive NET_ADMIN and does not modify host routes.

## Limitations

- Cloudflare Local Proxy mode in the official-client container is a separate mode; it is not the same as Xray's native imported profiles.
- Third-party WireGuard / MASQUE registrations are not Cloudflare's official desktop client. Cloudflare can change registration policy or restrict third-party sessions.
- MASQUE profiles include credentials. Protect profiles-xray/masque/*.json and .state/; do not publish them.
