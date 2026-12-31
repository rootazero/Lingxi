#!/usr/bin/env python3
"""Assemble the official dictionary release from built data. Never uploads.

Reads the files the core Makefile writes to DATA/out, attaches each source's notice, and hands a
recipe to release.build_release, which checks and hashes everything.

Usage: assemble.py --data core/data --release-id YY.M.D --output DIR [--base-url URL]
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import tomllib

if __package__:
    from . import release
else:
    import release

REPOSITORY = Path(__file__).resolve().parents[1]
DOWNLOADS = "https://github.com/rootazero/Lingxi/releases/download"

# id, kind, path below DATA/out, dependencies
RESOURCES = (
    ("official-base", "base", "base.lx", ("base-notice", "official-english", "official-emoji")),
    ("official-domain", "extension", "domain.lx", ("domain-notice",)),
    ("official-english", "english", "english-words.tsv", ("english-notice",)),
    ("official-emoji", "emoji", "emoji-annotations.tsv", ("emoji-notice",)),
    ("official-emoji-search", "emoji_search", "emoji-search.tsv", ("emoji-notice", "official-emoji")),
    ("official-levels", "levels", "levels-en.tsv", ("levels-notice",)),
    ("builtin-strokes", "auxiliary", "aux-strokes.tsv",
     ("builtin-strokes-metadata", "strokes-notice", "strokes-license")),
    ("builtin-strokes-metadata", "metadata", "aux-strokes-metadata.json", ("strokes-notice",)),
    ("wanxiang", "auxiliary", "auxiliary/wanxiang.tsv", ("wanxiang-metadata", "wanxiang-notice")),
    ("wanxiang-metadata", "metadata", "auxiliary/wanxiang-metadata.json", ("wanxiang-notice",)),
    ("moqi", "auxiliary", "auxiliary/moqi.tsv", ("moqi-metadata", "moqi-notice")),
    ("moqi-metadata", "metadata", "auxiliary/moqi-metadata.json", ("moqi-notice",)),
    ("base-notice", "license", "NOTICE-base.txt", ()),
    ("domain-notice", "license", "NOTICE-domain.txt", ()),
    ("english-notice", "license", "NOTICE-english.txt", ()),
    ("emoji-notice", "license", "NOTICE-emoji.txt", ()),
    ("levels-notice", "license", "NOTICE-levels-en.txt", ()),
    ("strokes-notice", "license", "NOTICE-auxiliary.txt", ()),
    ("strokes-license", "license", "LICENSE-OFL-1.1.txt", ()),
    ("wanxiang-notice", "license", "auxiliary/NOTICE-wanxiang.txt", ()),
    ("moqi-notice", "license", "auxiliary/NOTICE-moqi.txt", ()),
)
DEFAULTS = ("official-base", "official-domain", "official-english", "official-emoji",
            "official-emoji-search", "official-levels")
# Resource ID -> ID in core/dictionaries.toml, which holds the license expression and its sources.
REGISTERED = {
    "official-base": "comprehensive", "official-domain": "domain", "official-english": "english-words",
    "builtin-strokes": "auxiliary-strokes", "wanxiang": "wanxiang", "moqi": "moqi",
}


def registry() -> dict:
    document = tomllib.loads((REPOSITORY / "core/dictionaries.toml").read_text(encoding="utf-8"))
    return {entry["id"]: entry for entry in document["dictionary"] + document["asset"]}


def missing_license_texts(notices: str, sources: list[str]) -> list[str]:
    """License files of these sources whose full text is absent from the shipped notices."""
    texts = (path for source in sources
             for path in sorted((REPOSITORY / "core/assets/licenses" / source).glob("LICENSE*")))
    return [str(path.relative_to(REPOSITORY)) for path in texts
            if path.read_text(encoding="utf-8").strip() not in notices]


def assemble(data: Path, output: Path, release_id: str, base_url: str) -> dict:
    release.parse_version(release_id)  # New releases never use the older long form.
    registered = registry()
    paths = {resource_id: data / "out" / path for resource_id, _, path, _ in RESOURCES}
    kinds = {resource_id: kind for resource_id, kind, _, _ in RESOURCES}
    entries = []
    for resource_id, kind, _, dependencies in RESOURCES:
        notices = [paths[d] for d in dependencies if kinds[d] == "license"] or [paths[resource_id]]
        license_text = "See " + ", ".join(path.name for path in notices)
        if resource_id in REGISTERED:
            entry = registered[REGISTERED[resource_id]]
            text = "\n".join(path.read_text(encoding="utf-8") for path in notices)
            if missing := missing_license_texts(text, entry["notice"]):
                raise ValueError(f"{resource_id}: license text not shipped: {', '.join(missing)}")
            license_text = f"{entry['license']}; {license_text[0].lower()}{license_text[1:]}"
        entries.append({"id": resource_id, "kind": kind, "filename": paths[resource_id].name,
                        "format_version": 1, "dependencies": list(dependencies), "license": license_text})
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPOSITORY, text=True).strip()
    recipe = {"tool_revision": revision, "source_revision": revision,
              "capabilities": {"lx": 1, "english": 1, "emoji": 1, "auxiliary": 1},
              "default_resource_ids": list(DEFAULTS), "resources": entries}
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".assemble-", dir=output.parent) as temporary:
        source = Path(temporary)
        for path in paths.values():
            shutil.copyfile(path, source / path.name)
        (source / "recipe.json").write_text(json.dumps(recipe, ensure_ascii=False), encoding="utf-8")
        return release.build_release(source, output, release_id, base_url)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--data", type=Path, required=True)
    parser.add_argument("--release-id", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--base-url", help="defaults to this repository's dict-<release-id> release")
    args = parser.parse_args()
    manifest = assemble(args.data.resolve(), args.output.resolve(), args.release_id,
                        args.base_url or f"{DOWNLOADS}/dict-{args.release_id}")
    print(f"{args.output}: {len(manifest['resources'])} resources, "
          f"{sum(r['byte_length'] for r in manifest['resources'])} bytes")


if __name__ == "__main__":
    main()
