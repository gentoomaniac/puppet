#!/usr/bin/env python3
"""Print the image of a container as production runs it, from hiera/roles/*.yaml.

Usage: hiera-image.py CONTAINER
Containers with `ensure: absent` are being removed and do not count.
An image without a registry gets docker.io/, so podman needs no search registries.
"""
import pathlib
import sys

import yaml

ROLES_DIR = pathlib.Path(__file__).resolve().parents[2] / "hiera" / "roles"


def with_registry(image):
    first = image.split("/", 1)[0]
    has_registry = "/" in image and ("." in first or ":" in first or first == "localhost")
    return image if has_registry else f"docker.io/{image}"


def main():
    container = sys.argv[1]
    images = set()
    for path in sorted(ROLES_DIR.glob("*.yaml")):
        data = yaml.safe_load(path.read_text()) or {}
        instance = (data.get("docker::run_instance::instance") or {}).get(container)
        if instance and "image" in instance and instance.get("ensure") != "absent":
            images.add(instance["image"])
    if len(images) != 1:
        sys.exit(f"hiera-image: expected one image for container '{container}' in {ROLES_DIR}, found {sorted(images)}")
    print(with_registry(images.pop()))


main()
