#!/usr/bin/env python3
"""Reproduce the packaged stroke resource using cached official archives/PDF."""

import argparse
import json
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

from verify_manifest import REQUIRED_FIELDS

# The audited manifest keeps the per-character provenance; the published
# metadata only carries the display and verification fields.
METADATA_FIELDS = tuple(sorted(set(REQUIRED_FIELDS) | {"source_urls"}))


def build_metadata(manifest):
    """Return the slim metadata published next to the audited manifest."""
    missing = [field for field in METADATA_FIELDS if field not in manifest]
    if missing:
        raise ValueError(f"stroke manifest lacks metadata fields: {', '.join(missing)}")
    return {field: manifest[field] for field in METADATA_FIELDS}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sources", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    source = args.sources.resolve()
    output = args.output.resolve()
    scripts = Path(__file__).resolve().parent
    try:
        with zipfile.ZipFile(source / "Properties.zip") as archive:
            (source / "CNS_strokes_sequence.txt").write_bytes(archive.read("CNS_strokes_sequence.txt"))
        with zipfile.ZipFile(source / "MapingTables.zip") as archive:
            maps = []
            for name in sorted(archive.namelist()):
                if name.startswith("Unicode/CNS2UNICODE_") and name.endswith(".txt"):
                    path = source / Path(name).name
                    path.write_bytes(archive.read(name))
                    maps.extend(["--cns-map", str(path)])
        if not maps:
            raise ValueError("official archive contains no CNS-to-Unicode mappings")
        subprocess.run([sys.executable, str(scripts / "extract_gf_strokes.py"), "--pdf", str(source / "gf0023-2020.pdf"),
                        "--output", str(source / "mainland.tsv"), "--characters", str(source / "mainland-characters.txt"),
                        "--provenance", str(source / "gf-provenance.json")], check=True)
        subprocess.run([sys.executable, str(scripts / "build_strokes.py"), "--cns-sequence", str(source / "CNS_strokes_sequence.txt"),
                        *maps, "--mainland", str(source / "mainland.tsv"), "--required-mainland", str(source / "mainland-characters.txt"),
                        "--output", str(output / "aux-strokes.tsv"), "--manifest", str(output / "aux-strokes-manifest.json")], check=True)
        manifest_path = output / "aux-strokes-manifest.json"
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        manifest["gf_extraction"] = json.loads((source / "gf-provenance.json").read_text(encoding="utf-8"))
        manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        metadata_path = output / "aux-strokes-metadata.json"
        metadata_path.write_text(json.dumps(build_metadata(manifest), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        for name in ["NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt"]:
            shutil.copyfile(scripts.parents[1] / "assets/licenses/cns11643" / name, output / name)
        subprocess.run([sys.executable, str(scripts / "verify_strokes.py"), "--directory", str(output)], check=True)
    except (ValueError, OSError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        parser.exit(2, f"auxiliary-pack: {error}\n")


if __name__ == "__main__":
    main()
