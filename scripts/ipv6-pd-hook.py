#!/usr/bin/env python3
"""Update the Compose-managed IPv6 bridge from odhcp6c DHCPv6-PD state."""
from __future__ import annotations

import argparse
import ipaddress
import os
import re
import shlex
import subprocess
import sys
from pathlib import Path

ENV_KEY = "WARP_DOCKER_IPV6_SUBNET"
ACTIVE_STATES = {"bound", "updated", "rebound"}
LOST_STATES = {"unbound", "stopped"}


def read_env(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.exists():
        return values
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        values[key.strip()] = value.strip().strip("'").strip('"')
    return values


def write_env_value(path: Path, key: str, value: str) -> None:
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    output: list[str] = []
    replaced = False
    pattern = re.compile(rf"^\s*(?:export\s+)?{re.escape(key)}\s*=")
    for line in lines:
        if pattern.match(line):
            if not replaced:
                output.append(f"{key}={value}")
                replaced = True
        else:
            output.append(line)
    if not replaced:
        output.append(f"{key}={value}")
    path.write_text("\n".join(output) + "\n", encoding="utf-8")


def parse_lifetime(value: str, default: int) -> int:
    if value.lower() == "infinity":
        return 2**63 - 1
    try:
        return int(value)
    except ValueError:
        return default


def select_delegated_64(raw_prefixes: str, subnet_index: int) -> str:
    candidates: list[tuple[ipaddress.IPv6Network, list[ipaddress.IPv6Network]]] = []
    for entry in raw_prefixes.split():
        fields = entry.split(",")
        try:
            prefix = ipaddress.IPv6Network(fields[0], strict=False)
        except ValueError:
            continue
        if not prefix.network_address.is_global or prefix.prefixlen > 64:
            continue
        valid_lifetime = parse_lifetime(fields[2], 1) if len(fields) > 2 else 1
        if valid_lifetime <= 0:
            continue
        excluded: list[ipaddress.IPv6Network] = []
        for field in fields[3:]:
            if field.startswith("excluded="):
                try:
                    excluded.append(
                        ipaddress.IPv6Network(field.split("=", 1)[1], strict=False)
                    )
                except ValueError:
                    continue
        candidates.append((prefix, excluded))

    # Prefer the most-specific usable PD. A delegated /64 is used as-is;
    # larger delegations are divided into /64s using subnet_index.
    for prefix, excluded in sorted(candidates, key=lambda item: item[0].prefixlen, reverse=True):
        child_count = 1 << (64 - prefix.prefixlen)
        if subnet_index >= child_count:
            continue
        child_address = int(prefix.network_address) + (subnet_index << 64)
        child = ipaddress.IPv6Network((child_address, 64))
        if not any(child.overlaps(exclusion) for exclusion in excluded):
            return str(child)
    return ""


def compose_command(
    project_dir: Path,
    env_file: Path,
    base_files: list[Path],
    include_ipv6: bool,
    arguments: list[str],
) -> None:
    command = [
        "docker",
        "compose",
        "--project-directory",
        str(project_dir),
        "--env-file",
        str(env_file),
    ]
    for compose_file in base_files:
        command.extend(["-f", str(compose_file)])
    if include_ipv6:
        command.extend(["-f", str(project_dir / "docker-compose.ipv6.yml")])
    command.extend(arguments)
    subprocess.run(command, cwd=project_dir, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("state", choices=sorted(ACTIVE_STATES | LOST_STATES))
    parser.add_argument(
        "--project-dir", type=Path, default=Path(__file__).resolve().parents[1]
    )
    parser.add_argument(
        "--no-redeploy",
        action="store_true",
        help="only update .env; do not start or recreate Compose services",
    )
    args = parser.parse_args()

    project_dir = args.project_dir.resolve()
    env_file = project_dir / ".env"
    config = read_env(env_file)
    mode = os.environ.get(
        "WARP_DOCKER_IPV6_MODE", config.get("WARP_DOCKER_IPV6_MODE", "auto")
    ).lower()
    if mode == "manual":
        print("[ipv6-pd] manual mode selected; leaving the configured subnet unchanged.")
        return 0
    if mode != "auto":
        print("[ipv6-pd] WARP_DOCKER_IPV6_MODE must be auto or manual.", file=sys.stderr)
        return 2

    old_subnet = config.get(ENV_KEY, "")
    if args.state in ACTIVE_STATES:
        try:
            subnet_index = int(
                os.environ.get(
                    "WARP_DOCKER_IPV6_SUBNET_INDEX",
                    config.get("WARP_DOCKER_IPV6_SUBNET_INDEX", "0"),
                )
            )
        except ValueError:
            print("[ipv6-pd] WARP_DOCKER_IPV6_SUBNET_INDEX must be an integer.", file=sys.stderr)
            return 2
        if subnet_index < 0:
            print("[ipv6-pd] WARP_DOCKER_IPV6_SUBNET_INDEX must be non-negative.", file=sys.stderr)
            return 2
        new_subnet = select_delegated_64(os.environ.get("PREFIXES", ""), subnet_index)
        if not new_subnet:
            print(
                "[ipv6-pd] no usable global DHCPv6-PD prefix; "
                "a single SLAAC/IA_NA address is not a delegated routed prefix."
            )
    else:
        new_subnet = ""
        print(f"[ipv6-pd] DHCPv6-PD state is {args.state}; removing the IPv6 overlay.")

    if new_subnet != old_subnet:
        write_env_value(env_file, ENV_KEY, new_subnet)
        print(
            f"[ipv6-pd] updated {ENV_KEY}: "
            f"{old_subnet or 'none'} -> {new_subnet or 'IPv4-only'}"
        )
    else:
        print(f"[ipv6-pd] delegated subnet unchanged: {new_subnet or 'none'}")

    auto_redeploy = os.environ.get(
        "WARP_DOCKER_IPV6_AUTO_REDEPLOY",
        config.get("WARP_DOCKER_IPV6_AUTO_REDEPLOY", "1"),
    ) == "1"
    if args.no_redeploy or not auto_redeploy:
        print("[ipv6-pd] automatic Compose deployment disabled.")
        return 0

    raw_files = os.environ.get(
        "WARP_DOCKER_COMPOSE_FILE",
        config.get("WARP_DOCKER_COMPOSE_FILE", "docker-compose.yml"),
    )
    base_files: list[Path] = []
    for item in shlex.split(raw_files):
        compose_file = (project_dir / item).resolve()
        if project_dir not in compose_file.parents or not compose_file.is_file():
            print(f"[ipv6-pd] invalid Compose file path: {item}", file=sys.stderr)
            return 2
        base_files.append(compose_file)
    if not base_files:
        print("[ipv6-pd] WARP_DOCKER_COMPOSE_FILE must name a Compose file.", file=sys.stderr)
        return 2

    try:
        # All variants use Compose's project default network. Running down with
        # the base file removes that same managed network without requiring the
        # IPv6 subnet interpolation (important when PD is withdrawn).
        if new_subnet != old_subnet:
            compose_command(
                project_dir, env_file, base_files, False,
                ["down", "--remove-orphans"],
            )

        # Compose itself creates and owns the bridge/IPAM network. No separate
        # docker network create/rm step and no external network are necessary.
        compose_command(
            project_dir,
            env_file,
            base_files,
            bool(new_subnet),
            ["up", "-d", "--remove-orphans"],
        )
    except (OSError, subprocess.CalledProcessError) as exc:
        print(f"[ipv6-pd] Compose deployment failed: {exc}", file=sys.stderr)
        print("[ipv6-pd] .env has been updated; inspect Docker and retry the PD event.", file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
