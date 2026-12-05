# Single-client TUN gateway with macvlan

The gateway topology gives one WARP client its own LAN address. Other LAN devices can use that address as a next hop, while the container forwards traffic through its WARP client.

Two provider implementations are supported:

| Provider | Compose file | Egress implementation |
|---|---|---|
| Official Cloudflare client | `docker-compose.official-gateway.yml` | Official Linux WARP full-device tunnel + nftables forwarding/NAT |
| Xray-core + one WGCF/Usque profile | `docker-compose.xray-gateway.yml` | Xray TUN inbound + one selected native WireGuard or MASQUE outbound |

Both require a Linux Docker host and a macvlan network attached to the LAN-facing physical interface. Docker macvlan containers appear as separate Layer-2 devices. They cannot communicate directly with the host through the parent interface by default; use another LAN device for testing or create a host-side macvlan shim if host access is needed.

## 1. Create the external macvlan network

Replace the interface, subnet and gateway with values from your LAN. For a tagged VLAN, use the VLAN interface (for example `eno1.100`) as the parent.

~~~bash
docker network create -d macvlan \
  --subnet=192.168.1.0/24 \
  --gateway=192.168.1.1 \
  -o parent=eno1 \
  warp-macvlan
~~~

Reserve the gateway-container IPs in DHCP or your IPAM system so another host cannot receive them. The examples use `192.168.1.250` for the official client and `192.168.1.251` for Xray. Set `WARP_MACVLAN_NETWORK`, `WARP_GATEWAY_IPV4`, and `XRAY_GATEWAY_IPV4` in `.env` when using different values.

## 2. Official Cloudflare client gateway

~~~bash
docker compose -f docker-compose.official-gateway.yml up -d --build
docker logs -f warp-gateway
~~~

The container runs Cloudflare's official Linux client in full WARP mode. It enables the container network namespace's IPv4/IPv6 forwarding and adds nftables forwarding/MASQUERADE rules from `eth0` to `CloudflareWARP`. This is a routed gateway, not Cloudflare's desktop-only Local Proxy mode.

GOST SOCKS5 is disabled by default because the main service is an L3 gateway. To expose an additional unauthenticated SOCKS5 listener on the macvlan address, set:

~~~dotenv
WARP_GATEWAY_GOST_ENABLE=1
WARP_GATEWAY_SOCKS_PORT=1080
~~~

Then recreate the service. The SOCKS listener binds to `0.0.0.0` inside the container and is reachable as `192.168.1.250:1080` from the LAN.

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

Verify that the response contains `warp=on` or `warp=plus`. Also verify IPv4 and IPv6 separately; IPv6 gateway operation depends on upstream IPv6 support and firewall/NAT behavior.

## 5. Security and operational notes

- The SOCKS5 listeners in this project use `noauth` by default and bind to `0.0.0.0`. Restrict them with host/LAN firewall rules or configure authentication before allowing untrusted clients. Never publish them directly to the public Internet.
- A macvlan network consumes an address and a unique MAC address per container. Ensure the switch/router accepts multiple MAC addresses on the parent port.
- Docker macvlan is Linux-only and may be blocked by cloud providers or managed switches.
- macvlan containers generally cannot be reached directly from the Docker host through the parent interface. This is a Linux/macvlan behavior, not a WARP issue.
- The forwarding/NAT rules are installed in the container's network namespace. They do not enable IP forwarding on the Docker host itself.
- Cloudflare's WARP client applies its own routes and firewall rules. CI can validate image/configuration and Compose syntax, but cannot prove that every kernel, firewall and Cloudflare client policy will forward third-party LAN packets. Test from a separate LAN device before relying on the gateway.
- The official-client gateway uses its own `./data-gateway` registration directory. Never share registration state between containers.
- For multiple SOCKS5 egresses, use [official multi-client mode](proxy-mode.md#multiple-independent-official-client-socks5-exits) or [Xray multi-profile mode](xray-multi-ip.md); do not scale the single-profile TUN gateway for that use case.
