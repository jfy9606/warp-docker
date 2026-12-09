# Single-client TUN gateway with macvlan

The gateway topology gives one WARP client its own LAN address. Other LAN devices can use that address as a next hop, while the container forwards traffic through its WARP client.

Two provider implementations are supported:

| Provider | Compose file | Egress implementation |
|---|---|---|
| Official Cloudflare client | `docker-compose.official-gateway.yml` | Official Linux WARP full-device tunnel + nftables forwarding/NAT |
| Xray-core + one WGCF/Usque profile | `docker-compose.xray-gateway.yml` | Xray TUN inbound + one selected native WireGuard or MASQUE outbound |

Both require a Linux Docker host and a macvlan network attached to the LAN-facing physical interface. Docker macvlan containers appear as separate Layer-2 devices. They cannot communicate directly with the host through the parent interface by default; use another LAN device for testing or create a host-side macvlan shim if host access is needed.

## 1. Create the external macvlan network

The external network must have a user-defined IPv4 subnet because both gateway containers use a static IPv4 address. IPv6 is optional: the Compose files only request a static IPv6 address when the corresponding `.env` variable is set.

### IPv4-only network

For an IPv4-only LAN, create the network without `--ipv6` and without an IPv6 subnet/gateway:

~~~bash
docker network create -d macvlan \
  --subnet=192.168.1.0/24 \
  --gateway=192.168.1.1 \
  -o parent=eno1 \
  warp-macvlan
~~~

Leave `WARP_GATEWAY_IPV6` and `XRAY_GATEWAY_IPV6` unset or commented out in `.env`. Compose then omits the static IPv6 endpoint address, so the IPv4-only external network is valid.

### Dual-stack network

For a dual-stack LAN, use a valid IPv6 prefix routed on your LAN. This can be a ULA or a currently delegated GUA /64, provided the upstream router treats it as on-link/reachable for the macvlan parent network:

~~~bash
docker network create -d macvlan --ipv6 \
  --subnet=192.168.1.0/24 \
  --gateway=192.168.1.1 \
  --subnet=fd42:4242:2189:ac::/64 \
  --gateway=fd42:4242:2189:ac::1 \
  -o parent=eno1 \
  warp-macvlan
~~~

Set `WARP_GATEWAY_IPV6` and/or `XRAY_GATEWAY_IPV6` in `.env` to an unused address inside that IPv6 subnet. The examples use `192.168.1.250` / `fd42:4242:2189:ac::250` for the official client and `192.168.1.251` / `fd42:4242:2189:ac::251` for Xray. Set `WARP_MACVLAN_NETWORK`, `WARP_GATEWAY_IPV4`, and `XRAY_GATEWAY_IPV4` to match your environment. Reserve static addresses so they cannot be handed to another LAN device. For a changing ISP GUA prefix, recreate the external macvlan network with the current LAN /64 and update the selected IPv6 address, or use router-assigned SLAAC as described below.

Replace `eno1`, the subnets and gateways with values from your LAN. For a tagged VLAN, use the VLAN interface (for example `eno1.100`) as the parent.
 
### Router-assigned dynamic GUA with SLAAC

Docker also supports router-assigned IPv6 addresses on a macvlan network without an IPv6 IPAM subnet. For this mode, create the macvlan network with the required IPv4 subnet only. Docker disables IPv6 on the attached endpoint by default, so the endpoint must be reconnected with the per-interface sysctl that enables Router Advertisements:

~~~bash
docker network create -d macvlan \
  --subnet=192.168.1.0/24 \
  --gateway=192.168.1.1 \
  -o parent=eno1 \
  warp-macvlan
~~~

After Compose has created the gateway container, reconnect its macvlan endpoint (replace the container and IPv4 address as appropriate):

~~~bash
docker network disconnect warp-macvlan warp-gateway
docker network connect \
  --ip 192.168.1.250 \
  --driver-opt="com.docker.network.endpoint.sysctls=net.ipv6.conf.IFNAME.disable_ipv6=0" \
  warp-macvlan warp-gateway
~~~

The container already sets `net.ipv6.conf.all.accept_ra=2`, so it can process router advertisements after IPv6 is enabled on the endpoint. It should then obtain a current GUA using SLAAC without putting the ISP prefix into Docker IPAM. Repeat the endpoint reconnect after Compose recreates the container/network endpoint. For Xray, substitute `warp-xray-gateway` and `192.168.1.251`.

This is a router/SLAAC-managed address path: Docker does not select or preserve the GUA. The router's RA lifetime, firewall, and LAN policy determine reachability. This feature requires Docker support for per-endpoint sysctls.

## 2. Official Cloudflare client gateway

~~~bash
docker compose -f docker-compose.official-gateway.yml up -d --build
docker logs -f warp-gateway
~~~

The container runs Cloudflare's official Linux client in full WARP mode. It enables IPv4/IPv6 forwarding and uses an nftables `inet` NAT table to MASQUERADE both address families from `eth0` to `CloudflareWARP`. The nftables `inet` NAT feature requires Linux kernel 5.2 or newer. This is a routed gateway, not Cloudflare's desktop-only Local Proxy mode.

GOST SOCKS5 is disabled by default because the main service is an L3 gateway. To expose an additional unauthenticated SOCKS5 listener on the macvlan address, set:

~~~dotenv
WARP_GATEWAY_GOST_ENABLE=1
WARP_GATEWAY_SOCKS_PORT=1080
~~~

Then recreate the service. The GOST wildcard listener binds on IPv4 and IPv6; it is reachable as `192.168.1.250:1080` and `[fd42:4242:2189:ac::250]:1080` from the LAN.

## 3. Xray-core gateway

First create one or more WGCF/Usque profiles as described in [Xray profile registration](xray-warp-profiles.md). Start the gateway:

~~~bash
docker compose -f docker-compose.xray-gateway.yml up -d --build
docker logs -f warp-xray-gateway
~~~

Gateway mode loads exactly one profile. Set `XRAY_TUN_PROFILE` to its generated tag (for example `wg-home` or `masque-home`). If omitted, the first profile in sorted path order is selected. Other profile files are ignored by this gateway instance; use the multi-profile Compose file for multiple SOCKS5 exits instead.

The gateway creates Xray's `tun` inbound and selects the matching outbound. `autoSystemRoutingTable` directs the container's routed traffic into TUN, while `autoOutboundsInterface=auto` keeps Xray's own connections bound to the physical uplink to avoid routing loops. IP forwarding is enabled in the container namespace.

## 4. Route LAN clients through the gateway

The macvlan IP is a next hop, not a DHCP server or LAN router by itself. On each test client, temporarily replace its default route:

~~~bash
sudo ip route replace default via 192.168.1.250
curl https://cloudflare.com/cdn-cgi/trace
~~~

For Xray, use `192.168.1.251` instead. Restore the original gateway after the test. For permanent deployment, prefer a router static route or policy-based routing rule for a selected client/subnet before changing the whole LAN's DHCP default gateway. Keep a fallback path in case the WARP tunnel disconnects.

Verify the two address families separately. For example, from a Linux LAN client, route both families through the official gateway (or substitute the Xray gateway addresses):

~~~bash
sudo ip route replace default via 192.168.1.250
sudo ip -6 route replace default via fd42:4242:2189:ac::250 dev eth0
curl -4 https://cloudflare.com/cdn-cgi/trace
curl -6 https://cloudflare.com/cdn-cgi/trace
~~~

For Xray, use `192.168.1.251` and `fd42:4242:2189:ac::251`. The WARP profile must provide IPv6 tunnel addressing/routing. The upstream LAN must also route the ULA or global prefix correctly; IPv6 forwarding settings alone do not create an upstream route.

## 5. Security and operational notes

- The SOCKS5 listeners in this project use `noauth` by default and bind to `0.0.0.0`. Restrict them with host/LAN firewall rules or configure authentication before allowing untrusted clients. Never publish them directly to the public Internet.
- A macvlan network consumes an address and a unique MAC address per container. Ensure the switch/router accepts multiple MAC addresses on the parent port.
- Docker macvlan is Linux-only and may be blocked by cloud providers or managed switches.
- macvlan containers generally cannot be reached directly from the Docker host through the parent interface. This is a Linux/macvlan behavior, not a WARP issue.
- The forwarding/NAT rules are installed in the container's network namespace. They do not enable IP forwarding on the Docker host itself. The Docker daemon and the host IPv6 stack must already support IPv6; see [docker-ipv6.md](docker-ipv6.md).
- Cloudflare's WARP client applies its own routes and firewall rules. CI can validate image/configuration and Compose syntax, but cannot prove that every kernel, firewall and Cloudflare client policy will forward third-party LAN packets. Test from a separate LAN device before relying on the gateway.
- The official-client gateway uses its own `./data-gateway` registration directory. Never share registration state between containers.
- For multiple SOCKS5 egresses, use [official multi-client mode](proxy-mode.md#multiple-independent-official-client-socks5-exits) or [Xray multi-profile mode](xray-multi-ip.md); do not scale the single-profile TUN gateway for that use case.
