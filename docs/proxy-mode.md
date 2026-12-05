# Official Cloudflare WARP client

The official-client provider supports two network-delivery styles: a GOST SOCKS5 endpoint, or one WARP client acting as an L3 gateway on a macvlan address.

## One official client with SOCKS5

Start the default deployment:

~~~bash
docker compose up -d --build
docker logs -f warp
~~~

Verify the egress:

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
~~~

The Compose port mapping omits the host bind address. Docker therefore publishes it on all host IPv4 and IPv6 addresses when Docker IPv6 is enabled. GOST uses the wildcard listener `socks5://:1080`, which listens on both families. Test from the host over IPv6 with `curl --socks5-hostname '[::1]:1080' https://cloudflare.com/cdn-cgi/trace`. The proxy is unauthenticated unless you configure GOST authentication; restrict access with firewall rules and do not expose it to the public Internet. See [Docker IPv6 setup](docker-ipv6.md).

The Linux Cloudflare client runs full WARP mode inside the container's own network namespace. GOST provides the client-facing SOCKS5 endpoint; this is not Cloudflare's desktop-only Local Proxy feature and does not run `warp-cli mode proxy`.

## One official client as a macvlan gateway

Use the standalone gateway deployment:

~~~bash
docker compose -f docker-compose.official-gateway.yml up -d --build
docker logs -f warp-gateway
~~~

Before starting it, create an external macvlan network and reserve the gateway's IPv4 address. Follow [gateway-macvlan.md](gateway-macvlan.md) for the complete setup. The container enables IPv4/IPv6 forwarding and installs a dual-stack nftables `inet` NAT/MASQUERADE path from its LAN interface to `CloudflareWARP`. The external macvlan network must have both address families configured.

GOST is disabled by default in gateway mode. To add a SOCKS5 endpoint on the same macvlan address, set `WARP_GATEWAY_GOST_ENABLE=1` and optionally `WARP_GATEWAY_SOCKS_PORT=1080` in `.env`. The listener uses a dual-stack wildcard address inside the container.

## Multiple independent official-client SOCKS5 exits

~~~bash
docker compose -f docker-compose.official-multi.yml up -d --build
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

Each service has an independent network namespace, Cloudflare registration, tunnel state and GOST listener. The sample maps ports 1080 and 1081 on `0.0.0.0`. Add more service blocks to scale. Each service must have a unique persistent data directory; never share one `/var/lib/cloudflare-warp` between clients.

## UDP

The default GOST listener is SOCKS5. Configure an explicit GOST listener/UDP relay if your application requires UDP, then validate it end-to-end. Do not assume every GOST listener setting supports SOCKS5 UDP ASSOCIATE by default.

## Xray provider

For native WGCF WireGuard and Usque MASQUE profiles, choose either [Xray single-profile TUN gateway](gateway-macvlan.md#3-xray-core-gateway) or [Xray multi-profile SOCKS5 mode](xray-multi-ip.md).
