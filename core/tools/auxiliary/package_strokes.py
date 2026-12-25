#!/usr/bin/env python3
"""Reproduce the packaged stroke resource using cached official archives/PDF."""

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

from verify_manifest import REQUIRED_FIELDS

# The CNS archives are updated in place upstream, so a fresh download may differ. To adopt new
# files, update these digests and the figures in README.md after reviewing the changed table.
INPUT_SHA256 = {
    "Properties.zip": "3d56ef14cc8099893245dac58fe4718d2fa64812b9159352a98a4588ad3efa5c",
    "MapingTables.zip": "4502fcf7b433d679dee51127298929543ec7f4aa99be93cd219df1552bc3d2bf",
    "gf0023-2020.pdf": "0ff0890afc34c5e486edeebafb05350dec69a7bf0d1d75044d7d3f7b722ec3d0",
}
# Same inputs must give the same table; a mismatch means the tools changed the result.
TABLE_SHA256 = "a4d1f2e5bd6534905625eab7e3812bf637e6448f4bb45615487c3add0acfd081"

# The audited manifest keeps the per-character provenance; the published
# metadata only carries the display and verification fields.
METADATA_FIELDS = tuple(sorted(set(REQUIRED_FIELDS) | {"source_urls"}))


def check_inputs(source):
    """Reject official files other than the ones the published table was built from."""
    for name, expected in INPUT_SHA256.items():
        actual = hashlib.sha256((source / name).read_bytes()).hexdigest()
        if actual != expected:
            raise ValueError(f"{name} is not the pinned official file: expected SHA-256 {expected}, got {actual}")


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
        check_inputs(source)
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
        if manifest["table_sha256"] != TABLE_SHA256:
            raise ValueError(f"unexpected stroke table: expected SHA-256 {TABLE_SHA256}, got {manifest['table_sha256']}")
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
