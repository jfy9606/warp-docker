# warp-docker

Docker images and Compose deployments for Cloudflare WARP with two distinct operating modes.

## Mode A: official Cloudflare client + GOST

The default deployment uses Cloudflare's official headless client package (cloudflare-mesh), selects MASQUE and runs full WARP mode inside the container's own network namespace. GOST exposes a SOCKS5/HTTP proxy on port 1080; GOST's outbound connections use that isolated WARP route. The host's default route is not changed. The published SOCKS5 port binds to 127.0.0.1 by default to avoid exposing an unauthenticated proxy to the LAN or Internet.

~~~bash
docker compose up -d --build
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
~~~

Cloudflare's own Local Proxy is currently documented as a desktop-client feature, not a supported Linux CLI mode. This project therefore does not invoke `warp-cli mode proxy`: it uses the official Linux client's full WARP mode within the container namespace, then exposes only GOST's proxy listener to consumers. The container is isolated from the host network namespace, so the host's default route remains unchanged. The exact UDP behavior depends on the selected GOST listener configuration.

### Multiple independent official-client registrations

Each container needs its own WARP registration/state and network namespace. The supplied multi-instance file starts two isolated clients, with SOCKS5 ports 1080 and 1081:

~~~bash
docker compose -f docker-compose.official-multi.yml up -d --build
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

Add another service block with a unique host data directory and SOCKS5 port to expand the set. Do not mount the same WARP state directory into more than one container.

The official-client state lives under ./data. Back it up before changing package flavor or replacing the registration.

## Mode B: native Xray WireGuard / MASQUE profiles

The Xray deployment uses Xray-core's native WireGuard and Cloudflare MASQUE outbounds. It imports:
- WGCF-generated WireGuard profiles.
- Usque-generated MASQUE registration JSON.

One Xray process can load multiple profiles. Each profile creates one outbound and one SOCKS5 listener, allocated consecutively from XRAY_SOCKS_BASE_PORT. The default listener binds to 127.0.0.1.

Start with the [profile registration and import guide](docs/xray-warp-profiles.md):

~~~bash
cp .env.example .env
docker compose -f docker-compose.xray.yml build
# Create files under profiles-xray/wireguard/ and profiles-xray/masque/.
docker compose -f docker-compose.xray.yml up -d
~~~

The default MASQUE transport is HTTP/3 over QUIC, using the endpoint and certificate-key pair returned by Usque. HTTP/2 is available as an explicit fallback when each profile also supplies the distinct `endpoint_h2_pub_key` for its H2 endpoint. Xray's native MASQUE client uses the P-256 private key, edge public key and addresses supplied by Usque. WGCF's Curve25519 key is only for WireGuard.

### Optional TUN routing

TUN is opt-in because it changes the host's routing table. To route host traffic through the selected Xray profile:

~~~bash
docker compose -f docker-compose.xray.yml -f docker-compose.xray-tun.yml up -d --build
~~~

Choose the outbound tag in XRAY_TUN_PROFILE, such as wg-home or masque-home. Without a selection, the first sorted profile is used. See [Xray multi-profile mode](docs/xray-multi-ip.md).

## Component versions

| Component | Version |
|---|---:|
| GOST | 3.3.3 |
| Cloudflare headless client | Latest GA in Cloudflare APT repository |
| Xray-core | 26.11.9 |
| WGCF | 2.3.1 |
| Usque | 4.2.1 |
| Debian base | trixie-slim |
| Alpine build/runtime | 3.25 |

The Xray image verifies the pinned upstream binary SHA-256 values during build. The official image installs Cloudflare's headless client package without editing dpkg metadata.

## Profile and state security

Do not commit WARP credentials, account files, WGCF profiles or Usque JSON. The repository ignores the profile state and generated configs under profiles-xray. The official registration data is persisted in ./data or separate per-instance directories.

Third-party WireGuard and MASQUE registration behavior is controlled by Cloudflare and can change. Keep the official-client mode as the supported fallback when an imported profile stops working.

## Build and publish

The GitHub Actions workflow validates shell scripts and Compose files, then builds the official and Xray images for amd64 and arm64. The separate Build and publish workflow can publish the official GOST image to a registry when manually dispatched.
