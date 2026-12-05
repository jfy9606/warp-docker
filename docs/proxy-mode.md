# SOCKS5 proxy using the official Cloudflare WARP client

The Linux WARP client documentation supports full WARP mode and MASQUE, but Cloudflare documents its built-in **Local Proxy** as a desktop-client feature. This repository therefore does not run `warp-cli mode proxy` inside Linux containers.

Instead, it runs the official headless client in **full WARP mode inside the container's own network namespace**, then exposes a GOST SOCKS5/HTTP listener. Applications that connect to that listener have their outbound connections routed through the container's WARP tunnel. The host's default route is not changed.

## Start

~~~bash
docker compose up -d --build
docker logs -f warp
~~~

Test the proxy from the Docker host:

~~~bash
curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
~~~

The response should contain `warp=on` or `warp=plus`.

## Bind address and exposure

For safety, the default Compose mapping binds the unauthenticated proxy to `127.0.0.1:1080` on the host. To expose it to another machine, change the host-side bind address in `docker-compose.yml`, restrict access with firewall rules, and configure a GOST authentication method. Do not expose an unauthenticated proxy to the public Internet.

## Multiple independent official-client exits

Each container has its own network namespace, registration state, MASQUE tunnel and GOST listener. The repository includes a two-instance example:

~~~bash
docker compose -f docker-compose.official-multi.yml up -d --build

curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

Add another service with a unique data directory and SOCKS5 port to create another exit. Never mount the same `/var/lib/cloudflare-warp` directory into more than one container.

## UDP

The default GOST listener is intended for ordinary HTTP/SOCKS proxy traffic. Do not assume UDP relay is available from the default configuration: configure an appropriate GOST listener explicitly and test it end-to-end before relying on UDP applications.

## Alternative native Xray mode

When you need multiple independent WireGuard or MASQUE profiles in one process, use [Xray WARP profile mode](xray-warp-profiles.md). That mode imports WGCF/Usque profiles directly and can optionally add a TUN inbound.
