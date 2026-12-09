# Runtime logging and storage

## Default: discard container logs

Every Compose service in this repository uses the Docker logging driver configured by `WARP_LOG_DRIVER`. The default is `none`:

~~~dotenv
WARP_LOG_DRIVER=none
~~~

The `none` driver discards container stdout/stderr instead of writing Docker container log files. This avoids unbounded growth of the usual `json-file` logs under Docker's data directory.

The official-client containers also mount Cloudflare's `/var/log/cloudflare-warp` directory as a 16 MiB tmpfs. If the daemon writes file-based logs there, they stay in bounded memory rather than the container writable layer or a host bind mount. The tmpfs contents are lost when the container is removed or recreated.

**Consequence:** `docker logs` and `docker compose logs` cannot retrieve output from containers using the `none` driver. This is intentional for the storage-safe default. It does not disable WARP forwarding, SOCKS5, Xray, health checks, or networking.

## Temporarily enable bounded logs for troubleshooting

For temporary diagnostics, use Docker's `local` logging driver, which provides built-in log rotation (20 MiB per file, up to five files by default for roughly 100 MiB per container before compression):

~~~bash
WARP_LOG_DRIVER=local docker compose up -d --force-recreate
docker compose logs -f
~~~

For other deployment files, include the corresponding `-f` options, for example:

~~~bash
WARP_LOG_DRIVER=local docker compose -f docker-compose.official-multi.yml up -d --force-recreate
WARP_LOG_DRIVER=local docker compose -f docker-compose.official-gateway.yml up -d --force-recreate
WARP_LOG_DRIVER=local docker compose -f docker-compose.xray.yml up -d --force-recreate
WARP_LOG_DRIVER=local docker compose -f docker-compose.xray-gateway.yml up -d --force-recreate
~~~

To return to the storage-safe default, remove the override or set `WARP_LOG_DRIVER=none`, then recreate the services again. A logging-driver change only takes effect when the container is recreated; updating `.env` alone does not change an already running container.

Avoid switching to `json-file` without configuring rotation, because an unbounded log file can consume the Docker data partition.

## Cloudflare diagnostic qlog

The official Cloudflare client has qlog disabled by default. It is enabled only when `DEBUG_ENABLE_QLOG=1` is explicitly passed to an official-client service. Leave it unset or set it to `0` during normal operation; qlog is for short diagnostic sessions, not permanent logging.

This policy controls logs emitted by the project's containers. It does not disable or rotate the Docker daemon's own host logs, kernel logs, or logs managed by the host operating system. See the [Docker logging driver documentation](https://docs.docker.com/engine/logging/configure/) and the [local driver defaults](https://docs.docker.com/engine/logging/drivers/local/) for details.
