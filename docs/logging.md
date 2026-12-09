# Runtime logging and storage

## Default: bounded, rotating logs

Every Compose service uses Docker's `local` logging driver by default with automatic rotation and compression:

~~~dotenv
WARP_LOG_DRIVER=local
WARP_LOG_MAX_SIZE=5m
WARP_LOG_MAX_FILE=3
~~~

This retains at most **three log files of 5 MiB each per container** (about 15 MiB of log data per container before compression). When a new file is needed, the oldest rotated file is removed. The `local` driver is designed for efficient storage and disk use, and `docker logs` / `docker compose logs` remain available. See the [Docker local logging driver documentation](https://docs.docker.com/engine/logging/drivers/local/).

The retention limit is per container, not shared across the whole Compose project. For example, two official WARP instances each have their own 15 MiB log retention budget.

## Change the retention limit

Set the values in `.env` before creating or recreating the services. For example, to retain two 3 MiB files per container:

~~~dotenv
WARP_LOG_DRIVER=local
WARP_LOG_MAX_SIZE=3m
WARP_LOG_MAX_FILE=2
~~~

Recreate the deployment so Docker applies the new logging configuration:

~~~bash
docker compose up -d --force-recreate
~~~

For other deployment files, include the matching `-f` arguments. A logging-driver or rotation change does not retroactively change existing containers; they must be recreated. Docker documents that container logging options take effect when the container is created. See [Configure logging drivers](https://docs.docker.com/engine/logging/configure/).

## Optional: discard logs completely

For deployments where logs are not needed at all, set `WARP_LOG_DRIVER=none` and recreate the containers. In that mode, Docker does not retain container stdout/stderr and `docker logs` is unavailable. The default remains `local` so operators can inspect bounded logs when troubleshooting.

Do not switch to `json-file` without setting both `max-size` and `max-file`; its defaults are unbounded. See the [Docker JSON-file driver documentation](https://docs.docker.com/engine/logging/drivers/json-file/).

## Cloudflare diagnostic qlog and file logs

The official Cloudflare client has qlog disabled by default. It is enabled only when `DEBUG_ENABLE_QLOG=1` is explicitly passed to an official-client service. Leave it unset or set it to `0` during normal operation; qlog is for short diagnostic sessions, not permanent logging.

Official-client containers also mount Cloudflare's `/var/log/cloudflare-warp` directory as a 16 MiB tmpfs. If the daemon writes file-based logs there, they stay in bounded memory rather than the container writable layer or a host bind mount. The tmpfs contents are lost when the container is removed or recreated.

This policy controls logs emitted by the project's containers. It does not disable or rotate the Docker daemon's own host logs, kernel logs, or logs managed by the host operating system.
