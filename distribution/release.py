#!/usr/bin/env python3
"""Build and verify immutable dictionary releases; never uploads by default."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import tempfile
from urllib.parse import urlparse
from urllib.request import Request, urlopen

MAX_RELEASE_MANIFEST_BYTES = 256 * 1024
MAX_LEXICONS = 256  # native distribution adapter, excluding sidecars
KINDS = {"base", "extension", "english", "emoji", "emoji_search", "levels", "auxiliary", "metadata", "license", "wubi86"}
WUBI_SERIES = "wubi86-v1"


def safe_name(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", value) or value in {".", ".."}:
        raise ValueError(f"unsafe name: {value!r}")
    return value


def require_url(value):
    parsed = urlparse(value)
    if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password or parsed.fragment:
        raise ValueError("release URLs must use HTTPS without credentials or fragments")
    return value


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def validate_manifest(manifest):
    if manifest.get("schema_version") != 1:
        raise ValueError("unsupported manifest schema")
    if not re.fullmatch(r"\d{4}\.\d{2}\.\d{2}\.\d+", manifest["release_id"]):
        raise ValueError("invalid release_id")
    for field in ["tool_revision", "source_revision"]:
        if not re.fullmatch(r"[0-9a-f]{40}", manifest.get(field, "")):
            raise ValueError(f"{field} must be a pinned full revision")
    capabilities = manifest.get("capabilities")
    if not isinstance(capabilities, dict) or not capabilities or any(type(v) is not int or v < 1 for v in capabilities.values()):
        raise ValueError("invalid capabilities")
    resources = manifest["resources"]
    wubi = [r for r in resources if r["kind"] == "wubi86"]
    valid_wubi = (
        len(wubi) == 1 and capabilities.get("wubi86") == 1 and wubi[0]["filename"].endswith(".lx")
        if wubi else "wubi86" not in capabilities
    )
    if not valid_wubi:
        raise ValueError("wubi86 requires one .lx resource and capability wubi86:1")
    ids = [safe_name(x["id"]) for x in resources]
    names = [safe_name(x["filename"]) for x in resources]
    if not ids or len(ids) != len(set(ids)) or len(names) != len(set(names)) or "manifest.json" in names:
        raise ValueError("duplicate or reserved resource filename/id")
    if len([r for r in resources if r["kind"] == "base"]) != 1:
        raise ValueError("one base resource is required")
    if sum(r["kind"] in ("base", "extension") for r in resources) > MAX_LEXICONS:
        raise ValueError("release exceeds the 256 lexicon limit")
    if not manifest["default_resource_ids"] or not set(manifest["default_resource_ids"]).issubset(ids):
        raise ValueError("invalid default resource ids")
    by_id = {r["id"]: r for r in resources}
    for resource in resources:
        if resource["kind"] not in KINDS or resource["format_version"] != 1:
            raise ValueError("unsupported resource kind/format")
        if not resource.get("license", "").strip():
            raise ValueError("resource license evidence is required")
        if type(resource["byte_length"]) is not int or resource["byte_length"] < 1 or not re.fullmatch(r"[0-9a-f]{64}", resource["sha256"]):
            raise ValueError("invalid resource size/hash")
        require_url(resource["url"])
        if resource["version"] != manifest["release_id"]:
            raise ValueError("resource version differs from release")
        if not set(resource["dependencies"]).issubset(ids):
            raise ValueError("missing resource dependency")
        if resource["kind"] != "license" and not any(by_id[d]["kind"] == "license" for d in resource["dependencies"]):
            raise ValueError("resource needs a license dependency")
    # Reject dependency cycles before clients try resolving a required set.
    def visit(item, visiting, visited):
        if item in visiting:
            raise ValueError("cyclic resource dependency")
        if item in visited:
            return
        for dependency in by_id[item]["dependencies"]:
            visit(dependency, visiting | {item}, visited)
        visited.add(item)
    visited = set()
    for item in ids:
        visit(item, set(), visited)
    return manifest


def build_release(source: Path, output: Path, release_id: str, base_url: str) -> dict:
    if output.exists():
        raise FileExistsError(f"release output already exists: {output}")
    require_url(base_url)
    recipe = json.loads((source / "recipe.json").read_text(encoding="utf-8"))
    resources = []
    for entry in recipe["resources"]:
        name = safe_name(entry["filename"])
        path = source / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"missing or linked release input: {name}")
        resources.append({**entry, "version": release_id, "url": base_url.rstrip("/") + "/" + name,
                          "byte_length": path.stat().st_size, "sha256": digest(path)})
    manifest = validate_manifest({"schema_version": 1, "release_id": release_id,
                                 "tool_revision": recipe["tool_revision"], "source_revision": recipe["source_revision"],
                                 "capabilities": recipe["capabilities"],
                                 "default_resource_ids": recipe["default_resource_ids"], "resources": resources})
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".release-", dir=output.parent) as temporary:
        pending = Path(temporary) / "complete"
        pending.mkdir()
        for resource in resources:
            shutil.copyfile(source / resource["filename"], pending / resource["filename"])
        write_json(pending / "manifest.json", manifest)
        verify_release(pending)
        # mkdir reserves the destination. A concurrent publisher cannot replace it.
        output.mkdir()
        try:
            for path in pending.iterdir():
                path.rename(output / path.name)
        except BaseException:
            shutil.rmtree(output)
            raise
    return manifest


def read_manifest(directory: Path) -> dict:
    with (directory / "manifest.json").open("rb") as stream:
        data = stream.read(MAX_RELEASE_MANIFEST_BYTES + 1)
    if len(data) > MAX_RELEASE_MANIFEST_BYTES:
        raise ValueError("dictionary release manifest too large")
    return validate_manifest(json.loads(data.decode("utf-8")))


def verify_release(directory: Path, *, series: str | None = None) -> dict:
    manifest = read_manifest(directory)
    if series is not None:
        safe_name(series)
        has_wubi = manifest["capabilities"].get("wubi86") == 1
        if (series == WUBI_SERIES) != has_wubi:
            raise ValueError("the wubi86-v1 series and wubi86 capability must be used together")
    for resource in manifest["resources"]:
        path = directory / resource["filename"]
        if path.is_symlink() or not path.is_file() or path.stat().st_size != resource["byte_length"] or digest(path) != resource["sha256"]:
            raise ValueError(f"resource mismatch: {resource['filename']}")
    return manifest


def promote_channel(channel: dict, directory: Path, series: str, manifest_url: str) -> dict:
    if channel.get("schema_version") != 1:
        raise ValueError("unsupported channel schema")
    require_url(manifest_url)
    manifest = verify_release(directory, series=series)
    if manifest["release_id"] in channel.get("withdrawn_release_ids", []):
        raise ValueError("cannot promote withdrawn release")
    entry = dict(series=series, release_id=manifest["release_id"], manifest_url=manifest_url,
                 manifest_sha256=digest(directory / "manifest.json"), capabilities=manifest["capabilities"])
    return {**channel, "releases": [r for r in channel["releases"] if r["series"] != series] + [entry]}


def download(url, target):
    require_url(url)
    with urlopen(Request(url, headers={"User-Agent": "Lingxi-release-verifier/1"}), timeout=120) as response:
        require_url(response.url)
        with target.open("wb") as stream:
            shutil.copyfileobj(response, stream)


def verify_remote(manifest_url, expected_hash):
    with tempfile.TemporaryDirectory(prefix="lingxi-public-verification-") as temporary:
        root = Path(temporary)
        download(manifest_url, root / "manifest.json")
        if digest(root / "manifest.json") != expected_hash:
            raise ValueError("remote manifest mismatch")
        manifest = read_manifest(root)
        for resource in manifest["resources"]:
            download(resource["url"], root / resource["filename"])
        return verify_release(root)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("build")
    build.add_argument("--source", type=Path, required=True)
    build.add_argument("--output", type=Path, required=True)
    build.add_argument("--release-id", required=True)
    build.add_argument("--base-url", required=True)
    verify = commands.add_parser("verify")
    verify.add_argument("directory", type=Path)
    verify.add_argument("--series")
    remote = commands.add_parser("verify-remote")
    remote.add_argument("--manifest-url", required=True)
    remote.add_argument("--sha256", required=True)
    channel = commands.add_parser("channel")
    channel.add_argument("--channel", type=Path, required=True)
    channel.add_argument("--directory", type=Path, required=True)
    channel.add_argument("--series", required=True)
    channel.add_argument("--manifest-url", required=True)
    args = parser.parse_args()
    if args.command == "build":
        result = build_release(args.source, args.output, args.release_id, args.base_url)
    elif args.command == "verify":
        result = verify_release(args.directory, series=args.series)
    elif args.command == "verify-remote":
        result = verify_remote(args.manifest_url, args.sha256)
    else:
        result = promote_channel(json.loads(args.channel.read_text()), args.directory, args.series, args.manifest_url)
        args.channel.parent.mkdir(parents=True, exist_ok=True)
        pending = args.channel.with_suffix(".pending")
        write_json(pending, result)
        pending.replace(args.channel)
    print(json.dumps({"status": "verified", "release_id": result.get("release_id"), "schema_version": result["schema_version"]}))


if __name__ == "__main__":
    main()
