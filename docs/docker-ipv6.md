# Docker IPv6 / dual-stack setup

IPv4-only is the default for the official-client bridge deployments. No IPv6 subnet is allocated unless you explicitly opt in with `docker-compose.ipv6.yml` and provide `WARP_DOCKER_IPV6_SUBNET`. The macvlan gateway deployments also support IPv4-only operation; their IPv6 endpoint addresses are optional. IPv6 must be enabled in the Linux Docker Engine and available on the host's network before enabling a dual-stack deployment. Setting a container sysctl alone does not enable IPv6 in Docker.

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

The official single-client and official multi-client Compose projects use an IPv4-only bridge by default. To opt in to dual-stack, set an explicit IPv6 subnet in `.env` and add the IPv6 override file:

~~~dotenv
WARP_DOCKER_IPV6_SUBNET=<your-non-overlapping-IPv6-/64>
WARP_DOCKER_IPV6_GATEWAY_MODE=nat
~~~

Start either deployment with both Compose files:

~~~bash
docker compose -f docker-compose.yml -f docker-compose.ipv6.yml up -d --build
# or
docker compose -f docker-compose.official-multi.yml -f docker-compose.ipv6.yml up -d --build
~~~

The override requires `WARP_DOCKER_IPV6_SUBNET`; it has no implicit ULA or GUA fallback. Choose a prefix that does not overlap any LAN, VPN, macvlan, other Docker network or routed prefix. Use a private ULA that you select yourself for NAT mode, or a dedicated routed GUA /64 for native IPv6 routing.

### Native GUA routing (no NAT66)

To give the containers globally routable IPv6 addresses, use a dedicated /64 from a prefix routed to your site (normally a prefix delegated by the ISP):

~~~dotenv
WARP_DOCKER_IPV6_SUBNET=<dedicated-GUA-/64>
WARP_DOCKER_IPV6_GATEWAY_MODE=routed
~~~

This uses Docker bridge gateway mode `routed` for IPv6 while leaving IPv4 in its normal NAT mode. IPv6 packets leave the container with its own GUA source address; Docker does not perform IPv6 masquerading. This option requires Docker Engine 27.0 or newer; use Docker Engine 28.0 or newer for the documented direct-routing behavior to work consistently for remote hosts and other bridge networks.

A routed GUA setup requires all of the following:

1. The selected /64 must be part of a prefix routed to your site and must be separate from the /64 already used by the host's physical LAN. Do not reuse the host's current on-link /64. If the ISP delegates only one /64 and it is already used by the LAN, obtain an additional or larger delegated prefix; do not split a SLAAC /64 into smaller LAN subnets.
2. The LAN router must have a route for the Docker /64 via the Docker host's GUA on the LAN. For example, on the router: `ip -6 route replace <docker-gua-prefix>/64 via <docker-host-lan-gua>`. Make that route persistent using the router's network configuration.
3. IPv6 forwarding must be enabled on the Docker host, and its firewall must permit forwarding between the Docker bridge and the upstream interface. If the host learns its default route using Router Advertisements, preserve RA acceptance as described in section 2.
4. The upstream router/firewall must allow the delegated prefix and the required outbound traffic.

In routed mode, published IPv6 ports are reached directly on each container's GUA and container port. The existing `1080:1080` / `1081:1081` mappings continue to publish the IPv4 host ports; the IPv6 side uses the container's own address, such as `[<warp-container-gua>]:1080`, not the Docker host's GUA and host port. Docker still installs filtering for published container ports. Restrict IPv6 access with the host/router firewall.

> **Security:** GOST SOCKS5 is unauthenticated by default. A routed GUA can make the proxy globally reachable. Apply an IPv6 source allowlist or configure SOCKS authentication before enabling routed GUA on an Internet-reachable prefix.

### NAT mode

The default `nat` mode keeps IPv6 masquerading/port publishing through host addresses. It is suitable for the sample ULA subnet, and can also be used with a GUA subnet when host-address source NAT is desired instead of direct container addressing.

The host ports are published without an explicit host IP, and GOST listens on `socks5://:PORT` (dual-stack wildcard). The multi-client deployment retains one port per official client.

Test the single-client proxy over IPv4 and IPv6 from the Docker host:

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname '[::1]:1080' https://cloudflare.com/cdn-cgi/trace
~~~

For routed GUA mode, also test directly against the container's GUA from a LAN client:

~~~bash
curl --socks5-hostname '[<warp-container-gua>]:1080' https://cloudflare.com/cdn-cgi/trace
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
