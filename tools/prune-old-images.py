#!/usr/bin/env python3
"""Preview or apply Docker image retention after an accepted deployment."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def exited_configurators(containers: list[dict], projects: set[str]) -> list[dict]:
    candidates = []
    for container in containers:
        labels = container["Config"]["Labels"] or {}
        if labels.get("com.docker.compose.project") not in projects:
            continue
        service = labels.get("com.docker.compose.service") or container["Name"].lstrip("/")
        state = container["State"]
        if service == "configurator" and state["Status"] == "exited" and state["ExitCode"] == 0:
            candidates.append(container)
    return candidates


def protected_image_ids(
    images: list[dict],
    containers: list[dict],
    remove_containers: set[str],
    keep_refs: list[str],
) -> tuple[set[str], list[str]]:
    protected = {
        container["Image"] for container in containers
        if container["Id"] not in remove_containers
    }
    missing = []
    for ref in keep_refs:
        prefix = ref.removeprefix("sha256:")
        is_id = re.fullmatch(r"[0-9a-f]{12,64}", prefix)
        matches = {
            image["Id"] for image in images
            if ref in (image["RepoTags"] or []) or ref in (image["RepoDigests"] or [])
            or (is_id and image["Id"].removeprefix("sha256:").startswith(prefix))
        }
        if len(matches) > 1:
            raise ValueError(f"Ambiguous rollback image reference: {ref}")
        if not matches:
            missing.append(ref)
        protected.update(matches)
    return protected, missing


def removable_images(images: list[dict], protected: set[str]) -> set[str]:
    return {image["Id"] for image in images} - protected


def docker_output(*args: str) -> str:
    return subprocess.run(
        ["docker", *args], check=True, capture_output=True, text=True
    ).stdout


def docker_inspect(kind: str, ids: list[str]) -> list[dict]:
    return json.loads(docker_output(kind, "inspect", *ids)) if ids else []


def docker_mutation(*args: str) -> bool:
    result = subprocess.run(["docker", *args], check=False, text=True)
    if result.returncode:
        print(f"ERROR docker {' '.join(args)} exited with {result.returncode}", file=sys.stderr)
    return result.returncode == 0


def report_disk_space(stage: str) -> None:
    print(f"Disk space {stage} (df -h /):", flush=True)
    try:
        subprocess.run(["df", "-h", "/"], check=False)
    except FileNotFoundError:
        print("df is unavailable.")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--keep-image", action="append", default=[], help="Rollback image ID, tag or digest"
    )
    parser.add_argument(
        "--keep-from-file", action="append", type=Path, default=[],
        help="Rollback references, one per line",
    )
    parser.add_argument(
        "--remove-exited-configurator", action="append", default=[], metavar="PROJECT",
        help="Remove successful exited configurators in this Compose project",
    )
    parser.add_argument(
        "--prune-builder", action="store_true", help="Also prune dangling build cache"
    )
    parser.add_argument(
        "--allow-missing-keep", action="store_true", help="Continue if a rollback reference is missing"
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true", help="Execute the removals")
    mode.add_argument("--dry-run", action="store_true", help="Only preview removals (default)")
    args = parser.parse_args(argv)

    try:
        keep_refs = list(args.keep_image)
        for path in args.keep_from_file:
            for line in path.read_text(encoding="utf-8").splitlines():
                ref = line.strip()
                if ref and not ref.startswith("#"):
                    keep_refs.append(ref)

        running_ids = set(docker_output("ps", "-q", "--no-trunc").split())
        container_ids = running_ids | set(docker_output("ps", "-aq", "--no-trunc").split())
        containers = docker_inspect("container", sorted(container_ids))
        image_ids = sorted(set(docker_output("image", "ls", "--all", "--quiet", "--no-trunc").split()))
        images = docker_inspect("image", image_ids)

        projects = set(args.remove_exited_configurator)
        configurators = [
            container for container in exited_configurators(containers, projects)
            if container["Id"] not in running_ids
        ]
        protected, missing = protected_image_ids(
            images, containers, {container["Id"] for container in configurators},
            list(dict.fromkeys(keep_refs)),
        )
        if missing:
            message = f"Rollback images not found locally: {', '.join(missing)}"
            if not args.allow_missing_keep:
                raise ValueError(message)
            print(f"WARNING {message}", file=sys.stderr)
    except subprocess.CalledProcessError as error:
        print(f"ERROR {error}: {error.stderr.strip()}", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"ERROR {error}", file=sys.stderr)
        return 1

    remove = removable_images(images, protected)
    for image in sorted(images, key=lambda entry: entry["Id"]):
        image_id = image["Id"]
        action = "REMOVE" if image_id in remove else "KEEP"
        refs = sorted((image["RepoTags"] or []) + (image["RepoDigests"] or []))
        print(f"{action} {' '.join([image_id, *refs])}")
    for container in configurators:
        print(f"REMOVE CONTAINER {container['Id']} {container['Name']}")
    if not args.apply:
        if args.prune_builder:
            print("Would prune dangling build cache.")
        print("Dry run complete.")
        return 0

    report_disk_space("before cleanup")
    failed = False
    for container in configurators:
        container_id = container["Id"]
        try:
            current = docker_inspect("container", [container_id])
        except (subprocess.CalledProcessError, OSError, ValueError) as error:
            print(f"ERROR Could not recheck container {container_id}: {error}", file=sys.stderr)
            current = []
        if exited_configurators(current, projects) and docker_mutation("container", "rm", container_id):
            print(f"REMOVED CONTAINER {container_id}")
        else:
            print(f"KEEP CONTAINER {container_id}", file=sys.stderr)
            remove.discard(container["Image"])
            failed = True
    for image_id in sorted(remove):
        # The daemon rejects conflicts with containers created since the inventory.
        if not docker_mutation("image", "rm", "--no-prune", image_id):
            failed = True
    if args.prune_builder:
        print("Pruning dangling build cache:", flush=True)
        if not docker_mutation("builder", "prune", "-f"):
            failed = True
    report_disk_space("after cleanup")
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
