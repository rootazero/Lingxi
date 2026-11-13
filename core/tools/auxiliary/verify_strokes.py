#!/usr/bin/env python3
"""Shared release gate for the generated optional stroke auxiliary resource."""

import argparse
import hashlib
import json
import re
from pathlib import Path


FILES = ("aux-strokes.tsv", "aux-strokes-manifest.json", "NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt")


def validate(directory):
    for name in FILES:
        if not (directory / name).is_file():
            raise ValueError(f"missing {name}; run make auxiliary-pack from core/")
    table = (directory / FILES[0]).read_bytes()
    if not 0 < len(table) <= 16 * 1024 * 1024:
        raise ValueError("auxiliary table must be nonempty and <=16 MiB")
    manifest = json.loads((directory / FILES[1]).read_text(encoding="utf-8"))
    if not isinstance(manifest, dict) or manifest.get("format") != 1 or manifest.get("word_rule") != "stroke":
        raise ValueError("unsupported auxiliary manifest format/word rule")
    if manifest.get("table_sha256") != hashlib.sha256(table).hexdigest():
        raise ValueError("auxiliary table SHA-256 does not match manifest")
    codes = {}
    for number, line in enumerate(table.decode("utf-8").splitlines(), 1):
        if line.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 2 or len(fields[0]) != 1 or not re.fullmatch(r"[hspnz]{1,5}", fields[1]):
            raise ValueError(f"invalid auxiliary stroke row {number}")
        if fields[0] in codes:
            raise ValueError(f"duplicate auxiliary character at row {number}")
        codes[fields[0]] = fields[1]
    provenance = manifest.get("characters")
    if not isinstance(provenance, dict) or set(provenance) != set(codes):
        raise ValueError("auxiliary character provenance differs from table")
    if any(source not in {"GF0023-2020", "CNS11643"} for source in provenance.values()):
        raise ValueError("unknown auxiliary character source")
    mainland = sum(source == "GF0023-2020" for source in provenance.values())
    counts = manifest.get("counts")
    if not isinstance(counts, dict) or mainland != 8105 or counts.get("required_mainland") != 8105 or counts.get("missing_mainland") != 0:
        raise ValueError("auxiliary mainland coverage is incomplete")
    if counts.get("coded") != len(codes) or counts.get("mainland") != mainland or counts.get("cns_supplement") != len(codes) - mainland:
        raise ValueError("auxiliary coverage counts differ from resource")
    differences = manifest.get("regional_differences")
    if not isinstance(differences, dict) or counts.get("regional_sequence_differences") != len(differences):
        raise ValueError("auxiliary regional sequence difference audit is missing or inconsistent")
    for char, row in differences.items():
        if not isinstance(row, dict) or provenance.get(char) != "GF0023-2020" or row.get("gf_code") != codes[char]:
            raise ValueError("auxiliary regional audit differs from the chosen mainland code")
        cns_codes = row.get("cns_codes")
        if not isinstance(cns_codes, list) or not cns_codes or row.get("code_differs") != (codes[char] not in cns_codes):
            raise ValueError("auxiliary regional code difference audit is inconsistent")
    if counts.get("regional_code_differences") != sum(row["code_differs"] for row in differences.values()):
        raise ValueError("auxiliary regional code difference count is inconsistent")
    notice = (directory / FILES[2]).read_text(encoding="utf-8")
    license_text = (directory / FILES[3]).read_text(encoding="utf-8")
    if "OFL-1.1" not in notice or "data.gov.tw/dataset/5961" not in notice or "GF 0023-2020" not in notice:
        raise ValueError("auxiliary attribution is missing")
    if "SIL OPEN FONT LICENSE Version 1.1" not in license_text:
        raise ValueError("auxiliary OFL license text is missing")
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    args = parser.parse_args()
    try:
        counts = validate(args.directory)
    except (ValueError, OSError) as error:
        parser.exit(2, f"{error}\n")
    print(json.dumps(counts, sort_keys=True))


if __name__ == "__main__":
    main()
