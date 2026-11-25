#!/usr/bin/env python3
"""Validate release series independently of the recipe's pinned build tools."""
import argparse
import json
from pathlib import Path
import re

WUBI_SERIES = "wubi86-v1"
MAX_RELEASE_MANIFEST_BYTES = 256 * 1024


def safe_name(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", value) or value in {".", ".."}:
        raise ValueError(f"unsafe name: {value!r}")
    return value


def validate_release_series(manifest: dict, series: str) -> None:
    safe_name(series)
    capabilities = manifest.get("capabilities")
    resources = manifest.get("resources")
    if not isinstance(capabilities, dict) or not isinstance(resources, list):
        raise ValueError("invalid dictionary manifest capabilities or resources")
    has_capability = capabilities.get("wubi86") == 1
    has_wubi_resource = any(resource["kind"] == "wubi86" for resource in resources)
    if (series == WUBI_SERIES) != has_capability or has_capability != has_wubi_resource:
        raise ValueError("the wubi86-v1 series, wubi86 capability, and wubi86 resource must be used together")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--series", required=True)
    args = parser.parse_args()
    with args.manifest.open("rb") as stream:
        data = stream.read(MAX_RELEASE_MANIFEST_BYTES + 1)
    if len(data) > MAX_RELEASE_MANIFEST_BYTES:
        raise ValueError("dictionary release manifest too large")
    validate_release_series(json.loads(data.decode("utf-8")), args.series)


if __name__ == "__main__":
    main()
