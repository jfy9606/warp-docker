# Create and import WARP profiles for Xray

The Xray image includes pinned releases of [wgcf](https://github.com/ViRb3/wgcf) and [usque](https://github.com/Diniboy1123/usque), with SHA-256 verification during image build. Each registration must use its own state file/directory; do not reuse one registration for multiple independent exits.

## 1. Build the Xray tools image

~~~bash
docker compose -f docker-compose.xray.yml build
~~~

## 2. Create a WireGuard profile with WGCF

Create one state directory per WARP registration. The wgcf-account.toml file stays under .state while the generated WireGuard profile is placed in the import directory.

~~~bash
mkdir -p profiles-xray/.state/wgcf/home profiles-xray/wireguard

docker compose -f docker-compose.xray.yml run --rm --entrypoint sh xray -lc 'cd /profiles/.state/wgcf/home && wgcf register --accept-tos'

docker compose -f docker-compose.xray.yml run --rm --entrypoint sh xray -lc 'cd /profiles/.state/wgcf/home && wgcf generate --keepalive --profile /profiles/wireguard/home.conf'
~~~

Repeat with another state directory and a different output name for each independent registration. If you use a WARP+ key, bind it with WGCF's wgcf update --license-key in that registration directory before generating the profile.

## 3. Create a MASQUE profile with Usque

Usque registers and enrolls a P-256 MASQUE identity and writes its JSON configuration. Use a unique JSON file for each profile:

~~~bash
mkdir -p profiles-xray/masque

docker compose -f docker-compose.xray.yml run --rm --entrypoint usque xray -c /profiles/masque/home.json register --accept-tos
chmod 600 profiles-xray/masque/home.json
~~~

Repeat with a different JSON path for each MASQUE identity. Usque's JSON contains confidential registration material (including the private key, access token and license fields); protect the file and never commit it.

## 4. Start Xray and verify each SOCKS5 port

~~~bash
docker compose -f docker-compose.xray.yml up -d
docker logs -f warp-xray

curl --socks5-hostname 127.0.0.1:1080 https://cloudflare.com/cdn-cgi/trace
curl --socks5-hostname 127.0.0.1:1081 https://cloudflare.com/cdn-cgi/trace
~~~

The renderer sorts profile file paths and allocates consecutive ports starting at XRAY_SOCKS_BASE_PORT. It logs each mapping, for example:

~~~text
[xray] Imported /profiles/masque/home.json -> SOCKS5 127.0.0.1:1080 (masque-home)
[xray] Imported /profiles/wireguard/home.conf -> SOCKS5 127.0.0.1:1081 (wg-home)
~~~

The exact port assigned to a profile depends on all imported filenames, so check the container log after adding or removing profiles.

## Profile formats and compatibility

- WGCF output is a WireGuard INI profile. Xray imports the Interface private key and addresses plus the Peer public key, endpoint, allowed IPs and keepalive into its wireguard outbound.
- Usque output includes a P-256 ECDSA private key, Cloudflare edge public key, and assigned IPv4/IPv6 addresses. Xray imports these into streamSettings.method=masque and masqueSettings.warp.
- The default MASQUE mode is HTTP/3 (XRAY_MASQUE_ALPN=h3) via Usque's endpoint_v4 and endpoint_pub_key values.
- To use HTTP/2, set XRAY_MASQUE_ALPN=h2 and add endpoint_h2_pub_key to the JSON. Obtain the H2 edge certificate public key for the configured endpoint, then store the PEM value as endpoint_h2_pub_key. Do not copy endpoint_pub_key unless it has been verified to match the H2 endpoint.
- WGCF's WireGuard private key cannot be used for MASQUE. Usque's P-256 key cannot be used for WireGuard.

## File security

Keep profiles-xray/.state/, profiles-xray/wireguard/*.conf and profiles-xray/masque/*.json out of Git. The repository .gitignore excludes them by default. Back up these files securely if you need to preserve the WARP registrations.
