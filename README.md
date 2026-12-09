# warp-docker

Docker deployments for Cloudflare WARP through either the official Cloudflare client or native Xray-core WireGuard/MASQUE profiles.

## Deployment matrix

The project has two independent provider choices and two network-delivery choices:

| Provider | Single-client TUN + macvlan gateway | Multi-client SOCKS5 |
|---|---|---|
| Official Cloudflare client | `docker-compose.official-gateway.yml` — one official WARP client, a dedicated LAN IP, forwarding/NAT, optional GOST SOCKS5 | `docker-compose.official-multi.yml` — multiple isolated official clients, each with its own state and SOCKS5 port |
| Xray-core + WGCF/Usque | `docker-compose.xray-gateway.yml` — one selected profile, Xray TUN inbound, dedicated LAN IP | `docker-compose.xray.yml` — one Xray process, multiple WireGuard/MASQUE outbounds and per-profile SOCKS5 ports |

Use the simple Compose file for a single official-client SOCKS5 endpoint. The dedicated macvlan gateway files are L3 gateway deployments; they are not overlays on the host-network SOCKS configurations.

## Runtime logging and storage

All containers use Docker's rotating `local` logging driver by default, limited to 3 files of 5 MiB each per container (before compression). `docker logs` remains available, while log growth is bounded. Official WARP containers also keep `/var/log/cloudflare-warp` on a 16 MiB tmpfs. Adjust `WARP_LOG_MAX_SIZE` and `WARP_LOG_MAX_FILE` in `.env`; see [runtime logging and storage](docs/logging.md).

## IPv6 / dual-stack networking

IPv4-only is the default for the official-client bridge projects: they do not allocate an IPv6 subnet unless you explicitly opt in. To enable dual-stack, register `scripts/odhcp6c-hook.sh` as the host's odhcp6c state script and add `-f docker-compose.ipv6.yml` to the Compose command. The default auto mode reads DHCPv6-PD `PREFIXES`, chooses a /64 from a delegated /62 or larger prefix (or uses a delegated /64 as-is), lets Docker Compose create and manage its normal routed bridge network, and redeploys when the prefix changes. No external Docker network needs to be created manually. `WARP_DOCKER_IPV6_SUBNET` can remain empty. Manual mode remains available by setting `WARP_DOCKER_IPV6_MODE=manual` and supplying a dedicated GUA /64. A lone SLAAC address is not treated as a delegated prefix; if no usable PD is present the hook keeps the deployment IPv4-only. For native routed IPv6 without NAT66, this requires a return route on the LAN router via the Docker host, IPv6 forwarding, and Docker Engine 28.0 or newer for reliable remote routed-GUA access. Xray SOCKS inbounds use `::`, which accepts IPv6 and IPv4. The macvlan gateway deployments also accept IPv6 addresses when their external network and upstream LAN routing are configured accordingly.

Enable IPv6 in the Linux Docker daemon before opting in to the bridge IPv6 overlay. For GUA routing requirements, host sysctls, macvlan network creation and verification commands, see [Docker IPv6 setup](docs/docker-ipv6.md).

For IPv6 SOCKS testing, use an IPv6 loopback address from the Docker host:

~~~bash
curl --socks5-hostname '[::1]:1080' https://cloudflare.com/cdn-cgi/trace
~~~

For LAN gateway testing, use both an IPv4 route and an IPv6 route through the matching macvlan address. The Xray WireGuard profile must contain an IPv6 interface address and `::/0` in `AllowedIPs`; a Usque profile must include its `ipv6` address. IPv6 transport still depends on the host LAN, Docker/kernel configuration and the WARP registration supporting IPv6.


## 1. Official Cloudflare client

### One official client with SOCKS5

~~~bash
docker compose up -d --build
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
~~~

The default listener is published on all host IPv4 and IPv6 addresses at port 1080 (the Compose mapping omits a host bind address). It uses GOST as the client-facing SOCKS5 server; its outbound connections are routed by the official Linux WARP client running in full WARP mode inside the container's own network namespace.

Cloudflare currently documents its built-in **Local Proxy** mode as a desktop-client feature, not a supported Linux CLI mode. This project does not invoke `warp-cli mode proxy`; GOST provides the SOCKS5 facade.

### One official client as an L3 gateway

See [Single-client TUN gateway with macvlan](docs/gateway-macvlan.md). This gives the official WARP container its own LAN IP and enables forwarding/NAT through the `CloudflareWARP` tunnel interface:

~~~bash
docker compose -f docker-compose.official-gateway.yml up -d --build
~~~

GOST is disabled in this topology by default. Set `WARP_GATEWAY_GOST_ENABLE=1` to additionally expose a SOCKS5 listener on the gateway's macvlan IP.

### Multiple independent official clients

~~~bash
docker compose -f docker-compose.official-multi.yml up -d --build
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

Each service has a separate network namespace, registration state, WARP tunnel, GOST listener and host port. The examples bind SOCKS5 to `0.0.0.0`. Add another service block with a unique state directory and port to scale further. Never mount one official-client state directory into multiple containers.

## 2. Xray-core with WGCF / Usque profiles

The Xray image includes pinned versions of WGCF and Usque and verifies the downloaded release assets with SHA-256. It imports:

- WGCF-generated WireGuard `.conf` profiles into Xray's native WireGuard outbound.
- Usque-generated MASQUE JSON into Xray's native MASQUE outbound.

Read [Xray profile creation and import](docs/xray-warp-profiles.md) before generating credentials. Never commit the resulting files or registration state.

### One selected profile as a TUN gateway

~~~bash
docker compose -f docker-compose.xray-gateway.yml up -d --build
~~~

Set `XRAY_TUN_PROFILE` to one profile tag, such as `wg-home` or `masque-home`. If omitted, the renderer selects the first profile in sorted path order. Gateway mode loads only that profile and routes the container's forwarded traffic through the Xray TUN inbound. It assigns a separate LAN IP through the external macvlan network.

### One Xray process with multiple SOCKS5 exits

~~~bash
cp .env.example .env
docker compose -f docker-compose.xray.yml build
# Generate or copy WGCF/Usque profiles under profiles-xray/.
docker compose -f docker-compose.xray.yml up -d
~~~

Each profile receives its own Xray outbound and SOCKS5 inbound. The host-network listeners bind to `0.0.0.0` by default and use consecutive ports starting from `XRAY_SOCKS_BASE_PORT` (default 1080). Inspect the container log for the profile-to-port mapping.

The default MASQUE transport is HTTP/3 over QUIC. HTTP/2 can be selected with `XRAY_MASQUE_ALPN=h2` only when the profile contains the separate `endpoint_h2_pub_key` for the H2 endpoint.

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

The GitHub Actions workflow validates shell scripts and Compose files, tests generated Xray configurations (WireGuard, MASQUE H2/H3, multi-profile SOCKS and single-profile TUN gateway), then builds both images for linux/amd64 and linux/arm64.

## Network exposure and credentials

- SOCKS5 listeners use `noauth` by default and bind to `0.0.0.0` as requested. Restrict access with a firewall or add authentication before allowing untrusted clients. Never expose an unauthenticated SOCKS proxy directly to the public Internet.
- The macvlan gateway files require a pre-created external macvlan network; see [gateway networking](docs/gateway-macvlan.md). Docker macvlan is Linux-only and the host cannot normally reach a macvlan container through its parent interface.
- Official registration data is stored separately for each client. Back up the relevant `data` directory before changing packages or registration state.
- WGCF `.conf`, Usque JSON, private keys, access tokens and local account state must stay outside Git.
- Cloudflare may change third-party WireGuard/MASQUE registration policies. The official-client provider remains the fallback if an imported profile stops working.
