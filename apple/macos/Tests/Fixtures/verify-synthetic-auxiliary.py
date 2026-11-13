#!/usr/bin/env python3
"""Test-only packaging orchestration double; never validates official stroke provenance.

Only copied into temporary fixture trees by packaging tests. The real release
validator rejects these explicitly synthetic resources and has separate tests.
"""
import argparse
import hashlib
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--directory", type=Path, required=True)
args = parser.parse_args()
root = args.directory
manifest = json.loads((root / "aux-strokes-manifest.json").read_text())
assert manifest.get("synthetic_fixture"), "orchestration double accepts only explicit fixtures"
assert not any(key in manifest for key in ("gf_extraction", "sources", "source_urls")), "no fake official evidence"
table = (root / "aux-strokes.tsv").read_bytes()
assert table and hashlib.sha256(table).hexdigest() == manifest["table_sha256"]
rows = [line.split("\t") for line in table.decode().splitlines()]
assert len(rows) == 8105 and len({row[0] for row in rows}) == 8105
assert all(len(row) == 2 and len(row[0]) == 1 and row[1] == "h" for row in rows)
assert (root / "NOTICE-auxiliary.txt").read_text().strip()
assert (root / "LICENSE-OFL-1.1.txt").read_text().strip()
print(json.dumps({"synthetic_fixture_rows": len(rows)}))
