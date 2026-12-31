#!/usr/bin/env python3
"""Build and verify immutable dictionary releases; never uploads by default."""
import argparse
import datetime
import hashlib
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import re
import shutil
import tempfile
from urllib.parse import urlparse
from urllib.request import Request, urlopen

WUBI_SERIES = "wubi86-v1"
MAX_RELEASE_MANIFEST_BYTES = 256 * 1024
MAX_LEXICONS = 256  # native distribution adapter, excluding sidecars
KINDS = {"base", "extension", "english", "emoji", "emoji_search", "levels", "auxiliary", "metadata", "license", "wubi86"}
OFFICIAL_AUXILIARY_IDS = {"builtin-strokes", "wanxiang", "moqi"}
MAX_METADATA_BYTES = 64 * 1024
PUBLICATION_FILENAME_PATTERNS = {
    "base": r".+\.lx",
    "extension": r".+\.lx",
    "wubi86": r".+\.lx",
    "english": r"english-words\.tsv",
    "emoji": r"emoji-annotations\.tsv",
    "emoji_search": r"emoji-search\.tsv",
    "levels": r"levels-en\.tsv",
    "metadata": r".+\.json",
    "auxiliary": r".+\.tsv",
    "license": r"(?!.*(?:\.tsv|\.lx|\.json)$).+",
}
AUXILIARY_ROW = re.compile(r"[^\x00-\x7F]\t[a-z]+")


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
    has_capability = "wubi86" in capabilities
    wubi_version = capabilities.get("wubi86")
    if has_capability and (type(wubi_version) is not int or wubi_version != 1):
        raise ValueError("wubi86 capability must be the integer 1")
    wubi_resources = sum(resource["kind"] == "wubi86" for resource in resources)
    if (series == WUBI_SERIES) != has_capability or wubi_resources != int(has_capability):
        raise ValueError("the wubi86-v1 series, wubi86 capability, and exactly one wubi86 resource must be used together")


def require_url(value):
    parsed = urlparse(value)
    if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password or parsed.fragment:
        raise ValueError("release URLs must use HTTPS without credentials or fragments")
    return value


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def looks_like_auxiliary_table(path: Path) -> bool:
    with path.open("rb") as stream:
        data = stream.read(64 * 1024)
    if path.stat().st_size > len(data) and not data.endswith(b"\n"):
        data = data[:data.rfind(b"\n")] if b"\n" in data else b""
    try:
        text = data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return False
    rows = [line.rstrip() for line in text.splitlines()
            if line.strip() and not line.lstrip().startswith("#")]
    return bool(rows) and all(AUXILIARY_ROW.fullmatch(row) for row in rows)


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def parse_version(value) -> tuple[int, int, int]:
    """`YY.M.D` without leading zeros. A second release on one day uses the next day's date."""
    match = isinstance(value, str) and re.fullmatch(r"([0-9]{2})\.([1-9][0-9]?)\.([1-9][0-9]?)", value)
    if not match:
        raise ValueError(f"invalid version: {value!r}")
    year, month, day = map(int, match.groups())
    try:
        datetime.date(2000 + year, month, day)
    except ValueError as error:
        raise ValueError(f"invalid version: {value!r}: {error}") from None
    return year, month, day


def require_release_id(value) -> None:
    # IDs published up to 2026-12-27 look like 2026.12.27.1. They can still be offered and withdrawn.
    if isinstance(value, str) and re.fullmatch(r"[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+", value):
        return
    parse_version(value)


def validate_manifest(manifest):
    if manifest.get("schema_version") != 1:
        raise ValueError("unsupported manifest schema")
    require_release_id(manifest["release_id"])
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


def validate_publication(manifest: dict, directory: Path) -> None:
    """Enforce gates for newly built or promoted releases, not legacy verification."""
    resources = {resource["id"]: resource for resource in manifest["resources"]}
    for resource in manifest["resources"]:
        resource_id = resource["id"]
        kind = resource["kind"]
        if resource_id in OFFICIAL_AUXILIARY_IDS and kind != "auxiliary":
            raise ValueError(f"official auxiliary ID has the wrong kind: {resource_id}")
        if not re.fullmatch(PUBLICATION_FILENAME_PATTERNS[kind], resource["filename"]):
            raise ValueError(f"resource filename does not match its kind: {resource_id}")
        if kind != "auxiliary":
            try:
                auxiliary_content = looks_like_auxiliary_table(directory / resource["filename"])
            except OSError as error:
                raise ValueError(f"cannot inspect resource content: {resource_id}: {error}") from error
            if auxiliary_content:
                raise ValueError(f"non-auxiliary resource contains an auxiliary table: {resource_id}")
    pending = list(manifest["default_resource_ids"])
    defaults = set()
    while pending:
        resource_id = pending.pop()
        if resource_id in defaults:
            continue
        resource = resources[resource_id]
        if resource["kind"] in {"auxiliary", "wubi86"}:
            raise ValueError(f"default resources cannot include optional kind {resource['kind']}: {resource_id}")
        if resource["kind"] == "extension" and resource_id != "official-domain":
            raise ValueError(f"default resources and dependencies only allow official-domain, got {resource_id}")
        defaults.add(resource_id)
        pending.extend(resource["dependencies"])

    metadata_documents = {}
    for resource in manifest["resources"]:
        if resource["kind"] != "metadata":
            continue
        path = directory / resource["filename"]
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"missing or linked metadata: {resource['filename']}")
        if path.stat().st_size > MAX_METADATA_BYTES:
            raise ValueError(f"metadata exceeds 64 KiB: {resource['filename']}")
        try:
            metadata_documents[resource["id"]] = json.loads(path.read_text(encoding="utf-8"))
        except (UnicodeError, json.JSONDecodeError) as error:
            raise ValueError(f"invalid metadata JSON: {resource['filename']}: {error}") from error
        if not isinstance(metadata_documents[resource["id"]], dict):
            raise ValueError(f"metadata must be a JSON object: {resource['filename']}")

    auxiliary = [resource for resource in manifest["resources"] if resource["kind"] == "auxiliary"]
    metadata_parents = {resource["id"]: set() for resource in manifest["resources"]
                        if resource["kind"] == "metadata"}
    for resource in auxiliary:
        for dependency in resource["dependencies"]:
            if dependency in metadata_parents:
                metadata_parents[dependency].add(resource["id"])
    for metadata_id, parents in metadata_parents.items():
        if len(parents) != 1:
            raise ValueError(f"metadata requires exactly one auxiliary parent: {metadata_id}")
    if not auxiliary:
        return
    verifier_path = Path(__file__).resolve().parents[1] / "core/tools/auxiliary/verify_manifest.py"
    if not verifier_path.is_file():
        raise RuntimeError(
            "auxiliary publication requires the full pinned Lingxi tools checkout; "
            "core/tools/auxiliary/verify_manifest.py is missing"
        )
    spec = spec_from_file_location("_lingxi_auxiliary_verify_manifest", verifier_path)
    verifier = module_from_spec(spec)
    spec.loader.exec_module(verifier)
    validate_auxiliary_manifest = verifier.validate

    for resource in auxiliary:
        resource_id = resource["id"]
        if resource_id not in OFFICIAL_AUXILIARY_IDS:
            raise ValueError(f"unapproved official auxiliary table: {resource_id}")
        metadata_ids = [dependency for dependency in resource["dependencies"]
                        if resources[dependency]["kind"] == "metadata"]
        if len(metadata_ids) != 1:
            raise ValueError(f"auxiliary resource requires exactly one metadata dependency: {resource_id}")
        metadata = metadata_documents[metadata_ids[0]]
        if metadata.get("id") != resource_id:
            raise ValueError(f"auxiliary metadata ID does not match resource: {resource_id}")
        if metadata.get("source_kind") != "bundled" or metadata.get("redistribution") != "bundled_audited":
            raise ValueError(f"auxiliary resource must be bundled and bundled_audited: {resource_id}")
        metadata_resource = resources[metadata_ids[0]]
        try:
            validate_auxiliary_manifest(directory / metadata_resource["filename"], directory / resource["filename"])
        except (ValueError, TypeError) as error:
            raise ValueError(f"invalid auxiliary metadata: {resource_id}: {error}") from error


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
        validate_publication(manifest, pending)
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
        validate_release_series(manifest, series)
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
    validate_publication(manifest, directory)
    entry = dict(series=series, release_id=manifest["release_id"], manifest_url=manifest_url,
                 manifest_sha256=digest(directory / "manifest.json"), capabilities=manifest["capabilities"])
    return {**channel, "releases": [r for r in channel["releases"] if r["series"] != series] + [entry]}


def withdraw_release(channel: dict, release_id: str) -> dict:
    """Stops offering a release. Promote an older one afterwards to give its users a replacement."""
    if channel.get("schema_version") != 1:
        raise ValueError("unsupported channel schema")
    require_release_id(release_id)
    withdrawn = channel.get("withdrawn_release_ids", [])
    return {**channel, "releases": [r for r in channel["releases"] if r["release_id"] != release_id],
            "withdrawn_release_ids": withdrawn if release_id in withdrawn else [*withdrawn, release_id]}


def save_channel(path: Path, channel: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    pending = path.with_suffix(".pending")
    write_json(pending, channel)
    pending.replace(path)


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
    withdraw = commands.add_parser("withdraw")
    withdraw.add_argument("--channel", type=Path, required=True)
    withdraw.add_argument("--release-id", required=True)
    args = parser.parse_args()
    if args.command == "build":
        result = build_release(args.source, args.output, args.release_id, args.base_url)
    elif args.command == "verify":
        result = verify_release(args.directory, series=args.series)
    elif args.command == "verify-remote":
        result = verify_remote(args.manifest_url, args.sha256)
    else:
        channel = json.loads(args.channel.read_text())
        result = (withdraw_release(channel, args.release_id) if args.command == "withdraw"
                  else promote_channel(channel, args.directory, args.series, args.manifest_url))
        save_channel(args.channel, result)
    print(json.dumps({"status": "verified", "release_id": result.get("release_id"), "schema_version": result["schema_version"]}))


if __name__ == "__main__":
    main()
