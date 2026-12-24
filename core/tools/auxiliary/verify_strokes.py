#!/usr/bin/env python3
"""Shared release gate for the generated optional stroke auxiliary resource."""

import argparse
import json
import re
from pathlib import Path

from verify_manifest import REQUIRED_FIELDS
from verify_manifest import validate as validate_manifest


FILES = ("aux-strokes.tsv", "aux-strokes-manifest.json", "aux-strokes-metadata.json",
         "NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt")
METADATA = "aux-strokes-metadata.json"
SOURCE_URLS = {
    "https://data.gov.tw/dataset/5961",
    "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf",
}
REQUIRED_SOURCE_ROLES = {
    "CNS_strokes_sequence.txt", "CNS2UNICODE_Unicode 15.txt", "CNS2UNICODE_Unicode 2.txt",
    "CNS2UNICODE_Unicode 3.txt", "CNS2UNICODE_Unicode BMP.txt", "mainland.tsv", "mainland-characters.txt",
}
GF_PDF_SHA256 = "0ff0890afc34c5e486edeebafb05350dec69a7bf0d1d75044d7d3f7b722ec3d0"
GF_URL = next(url for url in SOURCE_URLS if url.endswith(".pdf"))
SHA256 = re.compile(r"[0-9a-f]{64}")


def validate_provenance(manifest):
    if "synthetic_fixture" in manifest:
        raise ValueError("synthetic auxiliary fixtures are not release resources")
    urls = manifest.get("source_urls")
    if not isinstance(urls, list) or any(not isinstance(url, str) for url in urls) or set(urls) != SOURCE_URLS or len(urls) != len(SOURCE_URLS):
        raise ValueError("auxiliary source URLs are missing or unexpected")
    if manifest.get("cns_license") != "OFL-1.1":
        raise ValueError("auxiliary CNS license identity is missing")
    if manifest.get("mainland_basis") != "GF0023-2020":
        raise ValueError("auxiliary mainland standard identity is missing")
    sources = manifest.get("sources")
    if not isinstance(sources, list) or not sources:
        raise ValueError("auxiliary source manifest is missing")
    names = set()
    for source in sources:
        if not isinstance(source, dict) or not isinstance(source.get("name"), str):
            raise ValueError("auxiliary source role is invalid")
        digest = source.get("sha256")
        if not isinstance(digest, str) or not SHA256.fullmatch(digest):
            raise ValueError("auxiliary source hash is invalid")
        if source["name"] in names:
            raise ValueError("duplicate auxiliary source role")
        names.add(source["name"])
    if names != REQUIRED_SOURCE_ROLES:
        raise ValueError("auxiliary source roles are incomplete")
    extraction = manifest.get("gf_extraction")
    if not isinstance(extraction, dict) or extraction.get("standard") != "GF0023-2020":
        raise ValueError("auxiliary GF extraction identity is missing")
    if extraction.get("source_url") != GF_URL:
        raise ValueError("auxiliary GF extraction URL is unexpected")
    if extraction.get("pdf_sha256") != GF_PDF_SHA256:
        raise ValueError("auxiliary GF extraction hash is invalid")
    counts = manifest.get("counts")
    if not isinstance(counts, dict) or extraction.get("records") != counts.get("required_mainland"):
        raise ValueError("auxiliary GF extraction record count is inconsistent")
    if not isinstance(extraction.get("method"), str) or "text-layer" not in extraction["method"]:
        raise ValueError("auxiliary GF extraction method is missing")


def validate_metadata(directory, manifest):
    """Validate the published slim metadata against the table and the audit manifest."""
    path = directory / METADATA
    if not path.is_file():
        raise ValueError(f"missing {METADATA}; run make auxiliary-pack from core/")
    metadata = validate_manifest(path, directory / FILES[0])
    allowed = set(REQUIRED_FIELDS) | {"source_urls"}
    unexpected = sorted(set(metadata) - allowed)
    if unexpected:
        raise ValueError(f"auxiliary metadata carries unexpected fields: {', '.join(unexpected)}")
    for field in sorted(set(metadata) & set(manifest)):
        if metadata[field] != manifest[field]:
            raise ValueError(f"auxiliary metadata disagrees with the audit manifest on {field}")
    return metadata


def validate(directory):
    for name in FILES:
        if not (directory / name).is_file():
            raise ValueError(f"missing {name}; run make auxiliary-pack from core/")
    table = (directory / FILES[0]).read_bytes()
    if not 0 < len(table) <= 16 * 1024 * 1024:
        raise ValueError("auxiliary table must be nonempty and <=16 MiB")
    manifest = validate_manifest(directory / FILES[1], directory / FILES[0])
    if manifest.get("word_rule") != "stroke":
        raise ValueError("unsupported auxiliary manifest word rule")
    validate_provenance(manifest)
    validate_metadata(directory, manifest)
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
    notice = (directory / FILES[3]).read_text(encoding="utf-8")
    license_text = (directory / FILES[4]).read_text(encoding="utf-8")
    if GF_PDF_SHA256 not in notice:
        raise ValueError("auxiliary GF PDF digest identity is missing from attribution")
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
