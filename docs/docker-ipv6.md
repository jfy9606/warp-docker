# Docker IPv6 / dual-stack setup

IPv4-only is the default for the official-client bridge deployments. Add `docker-compose.ipv6.yml` to enable IPv6 on the Compose-managed bridge. That bridge deliberately uses Docker's private ULA addressing with IPv6 NAT: containers do not need the ISP's changing GUA prefix, and outbound traffic is translated to the Docker host's current GUA.

Use macvlan, not routed bridge mode, when a container itself needs a LAN-facing GUA or independently reachable IPv6 address. The gateway Compose deployments already use an external macvlan network; see [gateway-macvlan.md](gateway-macvlan.md).

Docker Engine 27 or newer can automatically choose a host-specific ULA prefix for an IPv6-enabled user-defined bridge when no subnet is supplied. This repository intentionally does not hard-code an ULA in `.env` or Compose.

## 1. Enable IPv6 on the Compose bridge

No ISP prefix, DHCPv6-PD hook, static IPv6 subnet, or `fixed-cidr-v6` setting is needed for this bridge mode. Enable the overlay:

~~~bash
docker compose -f docker-compose.yml -f docker-compose.ipv6.yml up -d --build
~~~

For the multi-client deployment:

~~~bash
docker compose -f docker-compose.official-multi.yml -f docker-compose.ipv6.yml up -d --build
~~~

The overlay sets `enable_ipv6: true` and `com.docker.network.bridge.gateway_mode_ipv6: nat`, while leaving IPAM subnet selection to Docker. Docker assigns a private ULA to this user-defined bridge. IPv6 outbound packets are source-NATed to the host's currently usable GUA; the containers themselves do not receive directly reachable GUAs.

Inspect the allocated subnet and gateway mode:

~~~bash
docker network inspect warp-docker_default
docker exec warp ip -6 addr
docker exec warp ip -6 route
~~~

The project bridge remains IPv4-only when the overlay is omitted. Do not set `WARP_DOCKER_IPV6_SUBNET`: that variable and the previous DHCPv6-PD bridge hook are no longer used.

## 2. Enable host IPv6 forwarding

Docker's NATed IPv6 bridge requires host IPv6 forwarding and a working upstream IPv6 default route. Enable forwarding on Linux:

~~~ini
# /etc/sysctl.d/90-warp-docker-ipv6.conf
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.default.forwarding=1
~~~

Apply it:

~~~bash
sudo sysctl --system
~~~

If the host obtains its IPv6 default route through Router Advertisements (SLAAC), forwarding changes the kernel's default RA behavior. Set `accept_ra=2` on the actual upstream interface (replace `eno1` with your uplink):

~~~bash
sudo sysctl -w net.ipv6.conf.eno1.accept_ra=2
~~~

Do not set this blindly on a host using static IPv6 or PPPoE. Preserve the host's existing IPv6 routing design. Docker's NAT gateway mode uses the host address for outbound packets; no return route for a separate container GUA prefix is required.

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
