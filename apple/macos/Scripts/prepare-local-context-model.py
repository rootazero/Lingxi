#!/usr/bin/env python3
"""Offline, macOS-only model preparation/copy. Run with python3 -I; never downloads."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

RESOURCES = Path(__file__).resolve().parent.parent / "Resources" / "LocalContextModel"
MANIFEST = RESOURCES / "manifest.json"
MODEL_FILES = {"lm_step.ort", "model.json", "vocab.json"}
RUNTIME_NOTICES = {"LICENSE-ORT-MIT.txt", "ORT-ThirdPartyNotices.txt"}


def verify_file(path: Path, expected: dict) -> None:
    if path.stat().st_size != expected["bytes"]:
        raise ValueError("resource size mismatch")
    if hashlib.sha256(path.read_bytes()).hexdigest() != expected["sha256"]:
        raise ValueError("resource hash mismatch")


def verify(directory: Path, files: dict) -> None:
    if {path.name for path in directory.iterdir()} != files.keys() | {"manifest.json"}:
        raise ValueError("resource inventory mismatch")
    for name, expected in files.items():
        verify_file(directory / name, expected)
    if (directory / "manifest.json").read_bytes() != MANIFEST.read_bytes():
        raise ValueError("resource manifest mismatch")


def verify_bundle_resources(directory: Path, files: dict) -> None:
    for name in RUNTIME_NOTICES:
        verify_file(directory / name, files[name])
    # Notice-only L1 packages intentionally have no model manifest or weights.
    if {path.name for path in directory.iterdir()} != RUNTIME_NOTICES:
        verify(directory, files)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--prepare", nargs=2, metavar=("CACHED_MODEL_DIR", "NEW_DESTINATION"))
    action.add_argument("--copy", nargs=2, metavar=("VERIFIED_DIR", "NEW_DESTINATION"))
    action.add_argument("--verify", metavar="VERIFIED_DIR")
    action.add_argument("--copy-runtime-notices", metavar="NEW_DESTINATION")
    action.add_argument("--verify-bundle-resources", metavar="RESOURCE_DIR")
    args = parser.parse_args()
    files = json.loads(MANIFEST.read_bytes())["files"]
    if args.verify or args.verify_bundle_resources:
        verifier = verify if args.verify else verify_bundle_resources
        verifier(Path(args.verify or args.verify_bundle_resources), files)
        return
    if args.copy_runtime_notices:
        destination = Path(args.copy_runtime_notices)
        sources = {name: RESOURCES / name for name in RUNTIME_NOTICES}
    else:
        source, destination = map(Path, args.prepare or args.copy)
        if args.copy:
            verify(source, files)
        sources = {name: (source if args.copy or name in MODEL_FILES else RESOURCES) / name for name in files}
    if not args.copy:
        for name, path in sources.items():
            verify_file(path, files[name])
    # Refuse to overwrite an existing directory, including a previously signed bundle.
    destination.mkdir(parents=True, exist_ok=False)
    for name, path in sources.items():
        shutil.copyfile(path, destination / name)
    if not args.copy_runtime_notices:
        shutil.copyfile(MANIFEST, destination / "manifest.json")
    verify_bundle_resources(destination, files)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError):
        # Do not echo personal paths or arbitrary downloaded metadata.
        print("Local context resources unavailable or invalid", file=sys.stderr)
        sys.exit(1)
