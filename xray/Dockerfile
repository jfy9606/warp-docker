FROM alpine:3.25

ARG XRAY_VERSION=26.11.9
ARG WGCF_VERSION=2.3.1
ARG USQUE_VERSION=4.2.1
ARG TARGETARCH

RUN set -eux; \
    apk add --no-cache bash ca-certificates curl jq unzip; \
    case "${TARGETARCH:-$(uname -m)}" in \
      amd64|x86_64) \
        target_arch=amd64; xarch=64; \
        xray_sha=b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82; \
        wgcf_sha=4fb7a136aa470ece11d17949c7db07b040ec9c604742dc8680bcf1889f85d0c8; \
        usque_sha=4117e20695078af9c11edecd1a826c009bbc7ea0b7f64458612b4198910bc313 ;; \
      arm64|aarch64) \
        target_arch=arm64; xarch=arm64-v8a; \
        xray_sha=64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be; \
        wgcf_sha=710ab2d8ac145d81a4cf0c11bdb0e05914f77ae2a45f67b87e718d84b4cb7301; \
        usque_sha=c88b061c2a567f30813d7505637d1fb6fe7ec5898b5b61fd05122409fa5ad925 ;; \
      *) echo "unsupported architecture: ${TARGETARCH:-$(uname -m)}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/Xray-linux-${xarch}.zip" -o /tmp/xray.zip; \
    echo "${xray_sha}  /tmp/xray.zip" | sha256sum -c -; \
    unzip -o /tmp/xray.zip -d /usr/local/bin xray; \
    chmod 0755 /usr/local/bin/xray; \
    rm /tmp/xray.zip; \
    curl -fsSL "https://github.com/ViRb3/wgcf/releases/download/v${WGCF_VERSION}/wgcf_${WGCF_VERSION}_linux_${target_arch}" -o /usr/local/bin/wgcf; \
    echo "${wgcf_sha}  /usr/local/bin/wgcf" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/wgcf; \
    curl -fsSL "https://github.com/Diniboy1123/usque/releases/download/v${USQUE_VERSION}/usque_${USQUE_VERSION}_linux_${target_arch}.zip" -o /tmp/usque.zip; \
    echo "${usque_sha}  /tmp/usque.zip" | sha256sum -c -; \
    usque_member="$(unzip -Z1 /tmp/usque.zip | grep -E '(^|/)usque$' | head -n 1)"; \
    test -n "$usque_member"; \
    unzip -p /tmp/usque.zip "$usque_member" > /usr/local/bin/usque; \
    chmod 0755 /usr/local/bin/usque; \
    rm /tmp/usque.zip; \
    xray version; wgcf --help >/dev/null; usque version; \
    mkdir -p /etc/xray /profiles/wireguard /profiles/masque /profiles/.state/wgcf

COPY xray/entrypoint.sh xray/render-config.sh xray/healthcheck.sh /usr/local/bin/
RUN chmod 0755 /usr/local/bin/entrypoint.sh /usr/local/bin/render-config.sh /usr/local/bin/healthcheck.sh

ENV XRAY_VERSION=26.11.9
ENV WGCF_VERSION=2.3.1
ENV USQUE_VERSION=4.2.1
ENV XRAY_PROFILE_DIR=/profiles
ENV XRAY_CONFIG_FILE=/etc/xray/config.json
ENV XRAY_NETWORK_MODE=socks5
ENV XRAY_SOCKS_ENABLE=1
ENV XRAY_SOCKS_BASE_PORT=1080
ENV XRAY_SOCKS_LISTEN=0.0.0.0
ENV XRAY_MASQUE_ALPN=h3
ENV XRAY_TUN_ENABLED=0

WORKDIR /profiles
HEALTHCHECK --interval=30s --timeout=10s --start-period=20s --retries=3 CMD /usr/local/bin/healthcheck.sh
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
