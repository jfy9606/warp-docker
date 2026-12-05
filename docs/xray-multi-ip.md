# Xray WARP profile modes

Xray-core supports two distinct network-delivery modes in this project. Both use native Xray WireGuard and MASQUE outbounds imported from WGCF and Usque profiles.

## Multi-profile SOCKS5 mode

One Xray process loads all profile files and creates one independent outbound and SOCKS5 inbound per profile.

~~~bash
cp .env.example .env
docker compose -f docker-compose.xray.yml build
# Create profiles as described in xray-warp-profiles.md.
docker compose -f docker-compose.xray.yml up -d
~~~

The renderer scans:

- `profiles-xray/wireguard/*.conf`
- `profiles-xray/masque/*.json`

Files are sorted by path. Each profile receives a unique tag and a SOCKS5 listener with a consecutive port starting at `XRAY_SOCKS_BASE_PORT` (default 1080). The default listener is `::`, which Xray treats as a dual-stack wildcard for IPv6 and IPv4. The listener port is shared across both address families. The SOCKS UDP relay address is not hard-coded; Xray derives it from the local address that accepted the TCP session, allowing IPv4 and IPv6 clients to receive the matching relay address. Because SOCKS is `noauth` by default, apply firewall controls before exposing it to any untrusted network. Test IPv6 from the host with `curl --socks5-hostname '[::1]:1080' https://cloudflare.com/cdn-cgi/trace`.

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

Use the container logs to confirm the profile-to-port mapping. When using host networking, ensure the selected port range is not already occupied.

## Single-profile TUN gateway mode

For routed LAN traffic, use the separate macvlan deployment:

~~~bash
docker compose -f docker-compose.xray-gateway.yml up -d --build
~~~

This is intentionally a single-client gateway. Set `XRAY_TUN_PROFILE` to the profile tag, for example `wg-home` or `masque-home`. If omitted, the first sorted profile is selected. Other profile files are ignored by this gateway process. The Xray TUN inbound is enabled automatically and the container has its own IPv4 and IPv6 macvlan addresses with forwarding enabled. The WGCF profile must include an IPv6 interface address plus `::/0` in `AllowedIPs`, or the Usque JSON must include its `ipv6` field, for IPv6 traffic to traverse the profile.

Do not combine this file with `docker-compose.xray.yml`: the SOCKS deployment uses host networking, while the gateway deployment uses a separate macvlan network namespace. They are alternative topologies, not Compose overlays.

## Optional TUN in SOCKS mode

The legacy `docker-compose.xray-tun.yml` overlay still enables TUN in the host-network deployment. This changes the Docker host's routing table and is not the recommended LAN gateway. Use the macvlan gateway file when other devices should route through the Xray container.

## MASQUE details

- The default transport is HTTP/3 (`XRAY_MASQUE_ALPN=h3`) using Usque's `endpoint_v4` and `endpoint_pub_key`.
- HTTP/2 is an explicit fallback (`XRAY_MASQUE_ALPN=h2`) and requires a separate `endpoint_h2_pub_key` matching the H2 endpoint. Do not assume the H3 and H2 pins are interchangeable.
- WGCF's Curve25519 key is for WireGuard only. Usque's P-256 key is for MASQUE only.

## Limitations

- WGCF/Usque profiles are third-party registrations, not the official Cloudflare client. Cloudflare may alter registration behavior or restrict sessions.
- Usque JSON and WGCF profiles contain credentials. Keep them and their state directories out of Git.
- CI validates profile transformation, IPv6 profile fields and Xray config syntax, but a live Cloudflare handshake still requires real registration data and an end-to-end network test.
