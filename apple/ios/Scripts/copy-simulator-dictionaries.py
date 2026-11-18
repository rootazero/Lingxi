#!/usr/bin/env python3
"""Copy a known-good installed dictionary release to an iOS simulator App Group.

Development-only manual provisioning, without network access. The source must
already have passed the host App's native dictionary validation; this command
checks transport integrity, not the native lexical formats.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


# Matches DictionaryResource.installedPath in the shared Apple storage package.
CATEGORIES = {
    "base": "base", "english": "base", "emoji": "base",
    "emoji_search": "base", "levels": "base",
    "extension": "extensions", "auxiliary": "auxiliary",
}


def verify_file(path: Path, resource: dict) -> None:
    if path.stat().st_size != resource["byte_length"]:
        raise ValueError(f"Dictionary size mismatch: {path}")
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != resource["sha256"]:
        raise ValueError(f"Dictionary SHA-256 mismatch: {path}")


def receipt_for(active: str, path: Path, relative: Path, resource: dict) -> dict:
    seconds, nanoseconds = divmod(path.stat().st_mtime_ns, 1_000_000_000)
    return {
        "resource_id": resource["id"], "release_id": active,
        "relative_path": relative.as_posix(), "byte_length": resource["byte_length"],
        "sha256": resource["sha256"], "file_identity": {
            "modified_seconds": seconds, "modified_nanoseconds": nanoseconds,
        },
    }


def copy_installation(source: Path, destination: Path) -> str:
    source = source.resolve()
    destination = destination.resolve()
    if source == destination:
        raise ValueError("Source and destination must be different dictionary directories")
    active = json.loads((source / "active.json").read_text())["active"]
    if not isinstance(active, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", active):
        raise ValueError("Invalid installed release identity")
    manifest_path = Path("releases") / active / "manifest.json"
    manifest_bytes = (source / manifest_path).read_bytes()
    manifest = json.loads(manifest_bytes)
    if manifest["release_id"] != active or manifest["schema_version"] != 1:
        raise ValueError("Installed release identity or schema mismatch")
    resources = manifest["resources"]
    if not resources or not any(resource["kind"] == "base" for resource in resources):
        raise ValueError("Installed release has no base dictionary")
    files = []
    for resource in resources:
        filename = resource["filename"]
        if not filename or Path(filename).name != filename or filename in (".", ".."):
            raise ValueError("Invalid dictionary resource filename")
        category = CATEGORIES.get(resource["kind"])
        relative = (Path(category) / "official" if category else Path("releases")) / active / filename
        verify_file(source / relative, resource)
        files.append((relative, resource))

    state_file = destination / "active.json"
    state = json.loads(state_file.read_text()) if state_file.exists() else {"blocked": []}
    if state.get("active") not in (None, active):
        raise ValueError("Destination has a different active release; keep its installation unchanged")
    if active in state.get("blocked", []):
        raise ValueError("Destination previously blocked this release")
    existing_manifest = destination / manifest_path
    if existing_manifest.exists() and json.loads(existing_manifest.read_bytes()) != manifest:
        raise ValueError("Destination release identity already has a different manifest")

    receipts_file = destination / "receipts.json"
    has_receipts = receipts_file.exists() or receipts_file.is_symlink()
    receipts = json.loads(receipts_file.read_text()) if has_receipts else {}
    if state.get("active") == active:
        # Never mutate live payloads of an active release, even to repair a failed copy.
        if not existing_manifest.exists():
            raise ValueError("Active destination has no manifest")
        for relative, resource in files:
            target = destination / relative
            verify_file(target, resource)
            key = f"{active}/{resource['id']}"
            expected = receipt_for(active, target, relative, resource)
            if has_receipts and receipts.get(key) != expected:
                raise ValueError(f"Active destination receipt mismatch: {relative}")
            if not has_receipts:
                receipts[key] = expected
        if not has_receipts:
            # Older provisioning did not write receipts. Publish only after every live payload verifies.
            with tempfile.TemporaryDirectory(prefix="manual-copy-", dir=destination) as temporary:
                staged_receipts = Path(temporary) / "receipts.json"
                staged_receipts.write_text(json.dumps(receipts) + "\n")
                try:
                    os.link(staged_receipts, receipts_file)
                except FileExistsError:
                    # Do not overwrite an index published after the initial absence check.
                    existing = json.loads(receipts_file.read_text())
                    if any(existing.get(key) != receipt for key, receipt in receipts.items()):
                        raise ValueError("Active destination receipt mismatch") from None
        return active

    # Stage and verify the entire release before publishing any destination files.
    # Derive receipts from the staged copies, not source file metadata.
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="manual-copy-", dir=destination) as temporary:
        stage = Path(temporary)
        for relative, resource in files:
            copied = stage / relative
            copied.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / relative, copied)
            verify_file(copied, resource)
            receipts[f"{active}/{resource['id']}"] = receipt_for(active, copied, relative, resource)
        staged_manifest = stage / manifest_path
        staged_manifest.parent.mkdir(parents=True, exist_ok=True)
        staged_manifest.write_bytes(manifest_bytes)
        for relative in [*(relative for relative, _ in files), manifest_path]:
            target = destination / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            os.replace(stage / relative, target)
        staged_receipts = stage / "receipts.json"
        staged_receipts.write_text(json.dumps(receipts) + "\n")
        os.replace(staged_receipts, receipts_file)
        # The active record is last, so an interrupted new install remains inactive.
        state["active"] = active
        staged_state = stage / "active.json"
        staged_state.write_text(json.dumps(state) + "\n")
        os.replace(staged_state, state_file)
    return active


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True, help="Known-good installed dict directory (with active.json)")
    parser.add_argument("--destination", required=True, help="Explicit booted simulator UDID")
    args = parser.parse_args()
    group = subprocess.check_output([
        "xcrun", "simctl", "get_app_container", args.destination,
        "com.lingxi.app", "group.com.lingxi.shared",
    ], text=True).strip()
    destination = Path(group) / "dict"
    release = copy_installation(args.source, destination)
    print(f"Copied and verified dictionary release {release}: {destination}")
    print("Dismiss and reopen the Lingxi keyboard to activate L1.")


if __name__ == "__main__":
    main()
