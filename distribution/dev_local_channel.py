#!/usr/bin/env python3
"""Serve a development-only dictionary channel from core/data/out and core/data/levels.

This deliberately creates a temporary local release for simulator testing. It is
not a publication tool and must not be used as the production dictionary channel.
"""
import argparse
import hashlib
import http.server
import json
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path


FILES = (
    ("official-base", "base", "out/base.lx", ("dev-notice", "official-english", "official-emoji")),
    ("official-domain", "extension", "out/domain.lx", ("dev-notice",)),
    ("official-english", "english", "out/english-words.tsv", ("dev-notice",)),
    ("official-emoji", "emoji", "out/emoji-annotations.tsv", ("dev-notice",)),
    ("official-levels", "levels", "levels/levels-en.tsv", ("levels-notice",)),
    ("levels-notice", "license", "levels/NOTICE-levels-en.txt", ()),
    ("dev-notice", "license", "NOTICE-dev.txt", ()),
)

STROKE_ENTRIES = (
    ("builtin-strokes", "auxiliary", "out/aux-strokes.tsv",
     ("builtin-strokes-metadata", "strokes-notice", "strokes-license")),
    ("builtin-strokes-metadata", "metadata", "out/aux-strokes-metadata.json", ("strokes-notice",)),
    ("strokes-notice", "license", "out/NOTICE-auxiliary.txt", ()),
    ("strokes-license", "license", "out/LICENSE-OFL-1.1.txt", ()),
)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def repository_revision(repo: Path) -> str:
    return subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()


def make_release(repo: Path, root: Path, release_id: str, base_url: str) -> dict:
    source = repo / "core" / "data"
    entries = list(FILES)
    for table_id in ("wanxiang", "moqi"):
        notice_id = f"{table_id}-notice"
        metadata_id = f"{table_id}-metadata"
        entries.extend([
            (table_id, "auxiliary", f"out/auxiliary/{table_id}.tsv", (metadata_id, notice_id)),
            (metadata_id, "metadata", f"out/auxiliary/{table_id}-metadata.json", (notice_id,)),
            (notice_id, "license", f"out/auxiliary/NOTICE-{table_id}.txt", ()),
        ])
    required_auxiliary = [relative_path for _, _, relative_path, _ in entries[len(FILES):]]
    missing_auxiliary = [path for path in required_auxiliary if not (source / path).is_file()]
    if missing_auxiliary:
        raise FileNotFoundError(
            f"Missing generated auxiliary resources: {', '.join(missing_auxiliary)}. "
            "Generate them with: cd core && make auxiliary-wanxiang "
            "WANXIANG_CSV=/path/to/aux_code.csv AUX_MODE=release"
        )

    strokes_requested = any((source / entry[2]).is_file() for entry in STROKE_ENTRIES[:2])
    if strokes_requested:
        missing = [entry[2] for entry in STROKE_ENTRIES if not (source / entry[2]).is_file()]
        if missing:
            raise FileNotFoundError(
                f"Incomplete builtin strokes pack in core/data/out: {', '.join(missing)}. "
                "Generate the complete pack with: cd core && make auxiliary-pack"
            )
        entries.extend(STROKE_ENTRIES)
    else:
        print("Builtin strokes artifacts are absent; continuing without them. "
              "Generate them with: cd core && make auxiliary-pack")

    release = root / "releases" / release_id
    release.mkdir(parents=True)
    revision = repository_revision(repo)
    resources = []
    for resource_id, kind, relative_path, dependencies in entries:
        source_file = source / relative_path
        filename = source_file.name
        path = release / filename
        if resource_id == "dev-notice":
            path.write_text(
                "Development-only local simulator distribution.\n"
                "Source files are copied from core/data/out and core/data/levels and must not be published.\n",
                encoding="utf-8",
            )
        else:
            if not source_file.is_file():
                raise FileNotFoundError(source_file)
            shutil.copyfile(source_file, path)
        license_text = "Development-only repository release; see NOTICE-dev.txt."
        if resource_id == "levels-notice" or "levels-notice" in dependencies:
            license_text = "CEFR-J and Octanove; see NOTICE-levels-en.txt."
        if kind in {"auxiliary", "metadata"}:
            notice_id = next(dependency for dependency in dependencies if dependency.endswith("-notice"))
            notice_path = next(entry[2] for entry in entries if entry[0] == notice_id)
            license_text = f"Development-only auxiliary table; see {Path(notice_path).name}."
        resources.append({
            "id": resource_id,
            "kind": kind,
            "version": release_id,
            "format_version": 1,
            "dependencies": list(dependencies),
            "license": license_text,
            "filename": filename,
            "byte_length": path.stat().st_size,
            "sha256": sha256(path),
            "url": f"{base_url}/releases/{release_id}/{filename}",
        })
    manifest = {
        "schema_version": 1,
        "release_id": release_id,
        "tool_revision": revision,
        "source_revision": revision,
        "capabilities": {"lx": 1, "english": 1, "emoji": 1, "auxiliary": 1},
        "default_resource_ids": [
            "official-base", "official-domain", "official-english", "official-emoji", "official-levels",
        ],
        "resources": resources,
    }
    write_json(release / "manifest.json", manifest)
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()

    root = args.root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    server = http.server.ThreadingHTTPServer((args.bind, args.port), http.server.SimpleHTTPRequestHandler)
    server.RequestHandlerClass.directory = str(root)
    # SimpleHTTPRequestHandler reads the class directory only when constructed;
    # bind the directory through a small handler subclass for Python 3.11+.
    class Handler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, request, client_address, server_instance):
            super().__init__(request, client_address, server_instance, directory=str(root))

    server.RequestHandlerClass = Handler
    today = datetime.now(timezone.utc)
    release_id = f"{today:%y}.{today.month}.{today.day}"
    base_url = f"http://{args.bind}:{server.server_port}"
    manifest = make_release(args.repo.resolve(), root, release_id, base_url)
    release_path = root / "releases" / release_id / "manifest.json"
    write_json(root / "channel.json", {
        "schema_version": 1,
        "releases": [{
            "series": "dev-lx1",
            "release_id": release_id,
            "manifest_url": f"{base_url}/releases/{release_id}/manifest.json",
            "manifest_sha256": sha256(release_path),
            "capabilities": manifest["capabilities"],
        }],
        "withdrawn_release_ids": [],
    })
    print(f"LINGXI_LOCAL_CHANNEL_URL={base_url}/channel.json", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
