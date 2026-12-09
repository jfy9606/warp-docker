# Docker IPv6 / dual-stack setup

IPv4-only is the default for the official-client bridge deployments. The optional `docker-compose.ipv6.yml` configures a normal Compose-managed Docker bridge network. The host-side PD hook only supplies the current delegated prefix; Compose creates and owns the network. In automatic mode, `WARP_DOCKER_IPV6_SUBNET` may remain empty. The macvlan gateway deployments also support IPv4-only operation; their IPv6 endpoint addresses are optional. IPv6 must be enabled in the Linux Docker Engine and available on the host's network before enabling a dual-stack deployment. Setting a container sysctl alone does not enable IPv6 in Docker.

## 1. Enable IPv6 in the Docker daemon

IPv6 networking is supported by Docker Engine on Linux hosts. Merge the following settings into the existing `/etc/docker/daemon.json`; do not replace other daemon options already in use:

~~~json
{
  "ipv6": true,
  "fixed-cidr-v6": "fd00:dead:beef::/64"
}
~~~

The `fixed-cidr-v6` value configures the default `docker0` bridge. Replace the example ULA prefix with a prefix that does not overlap any existing LAN, VPN, container or routed network. User-defined Compose bridge networks use their own IPAM allocation. This repository leaves the official-client bridge IPv4-only by default; the optional Compose override enables IPv6 on that bridge when requested.

Restart Docker after editing the daemon configuration:

~~~bash
sudo systemctl restart docker
docker info
~~~

Restarting Docker can stop/recreate running containers, so schedule this during a maintenance window.

## 2. Enable host IPv6 forwarding

For gateway deployments and bridge networks using native routed GUA mode, the host must have IPv6 enabled and the kernel must permit forwarding. On a Linux host, create `/etc/sysctl.d/90-warp-docker-ipv6.conf`:

~~~ini
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.default.forwarding=1
~~~

Apply it:

~~~bash
sudo sysctl --system
~~~

If the host obtains its own upstream IPv6 address/default route through Router Advertisements (SLAAC), forwarding changes the kernel's default RA behavior. Set `accept_ra=2` on the actual upstream interface (replace `eno1` with the host's uplink):

~~~bash
sudo sysctl -w net.ipv6.conf.eno1.accept_ra=2
~~~

Do not set this blindly on a host using static IPv6 or PPPoE; preserve the host's existing IPv6 routing design.

## 3. Bridge-network SOCKS5 modes

The official single-client and official multi-client Compose projects are IPv4-only by default. For dynamic GUA, configure the host's DHCPv6-PD client to invoke `scripts/odhcp6c-hook.sh` as its state script. The hook consumes the `PREFIXES` environment variable supplied by odhcp6c; it never infers a routed prefix from a single SLAAC/IA_NA address.

Example for an odhcp6c-based host (adapt the interface and client configuration to your distribution):

~~~sh
odhcp6c -s /path/to/warp-docker/scripts/odhcp6c-hook.sh <wan-interface>
~~~

Start or enable the DHCPv6-PD client; do not run the IPv6 Compose `up` command while `WARP_DOCKER_IPV6_SUBNET` is still empty. When odhcp6c receives a usable delegated prefix and emits `bound`, the hook writes the prefix and starts Compose automatically. For manual mode, populate a real routed GUA /64 first, then run the Compose command directly.

Set the project directory and options in `.env`:

~~~dotenv
WARP_DOCKER_IPV6_MODE=auto
WARP_DOCKER_IPV6_SUBNET=
WARP_DOCKER_IPV6_GATEWAY_MODE=routed
WARP_DOCKER_IPV6_AUTO_REDEPLOY=1
WARP_DOCKER_COMPOSE_FILE=docker-compose.yml
~~~

The DHCPv6-PD state hook selects a /64 from a delegated /62 or larger prefix; a delegated /64 is used as-is. For a larger prefix, `WARP_DOCKER_IPV6_SUBNET_INDEX` selects the /64 index (default 0). It writes the selected subnet to `.env`, then runs Compose with the IPv6 overlay. Compose itself creates and manages the bridge with `gateway_mode_ipv6=routed`; do not run `docker network create` manually. On the first `bound` event, the hook starts the deployment. When the prefix changes, it runs Compose down/up so the managed network is recreated. When PD is withdrawn or unavailable, it removes the optional IPv6 overlay and leaves the deployment IPv4-only. Therefore, do not run the IPv6 Compose command before the PD hook has populated `WARP_DOCKER_IPV6_SUBNET`; the hook starts it automatically after receiving a usable prefix. To test the parser without starting containers, pass the actual `PREFIXES` value currently exported by your DHCPv6-PD client and add `--no-redeploy`. Do not substitute a documentation-only prefix or a made-up GUA into the live `.env`.

For a static deployment, set `WARP_DOCKER_IPV6_MODE=manual` and provide a dedicated routed GUA /64 in `WARP_DOCKER_IPV6_SUBNET`. Compose still creates and manages the network; simply run Compose with the IPv6 overlay. For the multi-client deployment, use `WARP_DOCKER_COMPOSE_FILE=docker-compose.official-multi.yml` and the matching base Compose file.

**SLAAC-only limitation:** a single GUA address is not a delegated prefix. A /64 advertised on the physical LAN is normally on-link there and cannot safely be reused as a separate Docker bridge subnet without a deliberate NDP-proxy/route design. This implementation does not guess or reuse it. If the ISP supplies only a SLAAC address and no PD, IPv6 remains disabled rather than silently allocating ULA or causing an on-link conflict.

### Native GUA routing (no NAT66)

The selected /64 must be routed back to the Docker host. If the ISP/router delegates a larger prefix, make sure the chosen child /64 is routed to the Docker host or is otherwise reachable through the LAN router. Enable IPv6 forwarding and permit forwarding in the host firewall. For direct routing behavior, use Docker Engine 28.0 or newer.

In routed mode, published IPv6 ports are reached directly on each container's GUA and container port. Restrict access with an IPv6 firewall: GOST SOCKS5 is unauthenticated by default.

Test the single-client proxy over IPv4 and IPv6 from the Docker host:

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname '[::1]:1080' https://cloudflare.com/cdn-cgi/trace
~~~

## 4. Xray multi-profile SOCKS5 mode

The Xray multi-profile Compose service uses host networking, so its listeners use the host's IPv6 stack rather than a Docker bridge network. Xray SOCKS inbounds default to `::`; Xray documents this as dual-stack IPv4/IPv6 listening.

Test a profile listener on both loopback families:

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname '[::1]:1080' https://cloudflare.com/cdn-cgi/trace
~~~

For actual IPv6 WARP egress, the selected imported profile must provide IPv6 tunnel data:

- WGCF: the `[Interface]` `Address` must include an IPv6 address, and the peer `AllowedIPs` should include `::/0`.
- Usque: the JSON must contain an `ipv6` address. The importer carries it into Xray's native MASQUE outbound.

The inbound socket being dual-stack does not make an IPv4-only WARP profile capable of carrying IPv6 traffic.

## 5. IPv4-only and dual-stack macvlan gateway modes

Both gateway Compose files attach to an external macvlan network and require a user-defined IPv4 subnet for their static IPv4 addresses. IPv6 is optional. For an IPv4-only LAN, create the network without `--ipv6` and omit the gateway IPv6 variables from `.env`:

~~~bash
docker network create -d macvlan \
  --subnet=192.168.1.0/24 \
  --gateway=192.168.1.1 \
  -o parent=eno1 \
  warp-macvlan
~~~

For dual-stack, add an IPv6 subnet and gateway. Replace the sample prefix and `eno1` with values routed on the actual LAN:

~~~bash
docker network create -d macvlan --ipv6 \
  --subnet=192.168.1.0/24 \
  --gateway=192.168.1.1 \
  --subnet=fd42:4242:2189:ac::/64 \
  --gateway=fd42:4242:2189:ac::1 \
  -o parent=eno1 \
  warp-macvlan
~~~

When using the dual-stack network, set `WARP_GATEWAY_IPV6` and/or `XRAY_GATEWAY_IPV6` to an unused IPv6 address within that subnet. Leave those variables unset/commented for IPv4-only operation; the Compose files then omit the static IPv6 endpoint address.

The example uses these reserved addresses:

| Gateway | IPv4 | IPv6 |
|---|---|---|
| Official client | `192.168.1.250` | `fd42:4242:2189:ac::250` |
| Xray | `192.168.1.251` | `fd42:4242:2189:ac::251` |

Set `WARP_MACVLAN_NETWORK`, `WARP_MACVLAN_IPV6_SUBNET`, `WARP_MACVLAN_IPV6_GATEWAY`, `WARP_GATEWAY_IPV4`, `WARP_GATEWAY_IPV6`, `XRAY_GATEWAY_IPV4` and `XRAY_GATEWAY_IPV6` in `.env` to match the network you created. Reserve the IPv4 and IPv6 addresses so they cannot be handed to another LAN device.

Start one of the gateway variants:

~~~bash
docker compose -f docker-compose.official-gateway.yml up -d --build
# or
docker compose -f docker-compose.xray-gateway.yml up -d --build
~~~

The containers enable IPv6 on their LAN interface and set IPv6 forwarding. The official-client gateway uses an nftables `inet` NAT table so the same MASQUERADE rule applies to IPv4 and IPv6; this requires Linux kernel 5.2 or newer. Xray gateway mode routes `::/0` into its TUN inbound and depends on the selected profile containing usable IPv6 addressing/routing.

A separate Linux LAN client can temporarily route IPv6 through the official gateway:

~~~bash
sudo ip -6 route replace default via fd42:4242:2189:ac::250 dev eth0
curl -6 https://cloudflare.com/cdn-cgi/trace
~~~

Use `fd42:4242:2189:ac::251` for the Xray gateway. If the client already has another default route, save it before testing and restore it afterward. For permanent use, prefer a router static route or policy-based route for a selected client/subnet.

## 6. Verify and troubleshoot

From the Docker host:

~~~bash
docker network inspect warp-docker_default
docker exec warp ip -6 addr
docker exec warp ip -6 route
~~~

For an official gateway:

~~~bash
docker exec warp-gateway ip -6 addr
docker exec warp-gateway ip -6 route
docker exec warp-gateway nft list table inet warp_docker_nat
~~~

For the Xray gateway, inspect the container logs and ensure the selected WGCF/Usque profile actually includes IPv6 tunnel data.

Common causes of IPv6 failure:

- The Docker daemon has not been restarted with IPv6 enabled.
- The host has only a link-local IPv6 address, or no IPv6 default route.
- The LAN macvlan network was created without `--ipv6` and an IPv6 subnet/gateway.
- A profile is IPv4-only (missing WGCF IPv6 address/route or Usque `ipv6`).
- Host, router or container firewall rules block IPv6 forwarding or ICMPv6 Packet Too Big messages.
- A ULA prefix is being used without a matching route/NAT path to the upstream network.
- The Docker host runs Docker Desktop for macOS/Windows; Docker macvlan is Linux-only.

SOCKS5 listeners remain unauthenticated by default. Binding them on IPv6 makes them reachable on the LAN's IPv6 addresses as well; firewall them or configure GOST/Xray authentication before allowing untrusted clients.
