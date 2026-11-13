#!/usr/bin/env python3
"""Validate a governed auxiliary-table manifest and its canonical table bytes."""

import argparse
import hashlib
import json
import re
from pathlib import Path


ID = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
COMPATIBILITIES = {"none", "ziranma", "xiaohe"}
FORMATS = {"lingxi-aux-tsv-v1"}
WORD_RULES = {"none", "first_last", "stroke"}
SOURCE_KINDS = {"bundled", "user_import"}
REDISTRIBUTION = {"bundled_audited", "user_supplied", "blocked"}
REQUIRED_FIELDS = {
    "schema_version", "id", "display_name", "compatibility", "format", "word_rule",
    "table_sha256", "source_kind", "source_name", "redistribution", "license_evidence",
    "record_counts",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate_counts(value):
    require(isinstance(value, dict), "record_counts must be an object")
    require(set(value) == {"read", "usable", "skipped"}, "record_counts fields are invalid")
    for name, count in value.items():
        require(isinstance(count, int) and not isinstance(count, bool) and count >= 0,
                f"record_counts.{name} must be a non-negative integer")
    require(value["usable"] <= value["read"], "usable record count exceeds read count")
    require(value["skipped"] <= value["read"], "skipped record count exceeds read count")


def validate(manifest_path: Path, table_path: Path):
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(f"invalid manifest JSON: {error}") from error
    require(isinstance(manifest, dict), "manifest must be an object")
    require(REQUIRED_FIELDS <= set(manifest), "manifest fields are incomplete")
    require(manifest["schema_version"] == 1, "unsupported manifest schema version")
    require(isinstance(manifest["id"], str) and ID.fullmatch(manifest["id"]), "manifest ID is unsafe")
    require(isinstance(manifest["display_name"], str) and manifest["display_name"], "display name is missing")
    require(manifest["compatibility"] in COMPATIBILITIES, "unsupported auxiliary compatibility")
    require(manifest["format"] in FORMATS, "unsupported auxiliary table format")
    require(manifest["word_rule"] in WORD_RULES, "unsupported auxiliary word rule")
    require(manifest["source_kind"] in SOURCE_KINDS, "unsupported auxiliary source kind")
    require(isinstance(manifest["source_name"], str) and manifest["source_name"], "source name is missing")
    require(manifest["redistribution"] in REDISTRIBUTION, "unsupported redistribution state")
    require(isinstance(manifest["license_evidence"], str) and manifest["license_evidence"],
            "license evidence is missing")
    if manifest["redistribution"] == "bundled_audited":
        require(manifest["source_kind"] == "bundled", "bundled resource must have bundled source kind")
        require(manifest["license_evidence"] != "user_supplied_or_unknown",
                "bundled resource requires audited license evidence")
    validate_counts(manifest["record_counts"])

    try:
        table = table_path.read_bytes()
    except OSError as error:
        raise ValueError(f"cannot read auxiliary table: {error}") from error
    digest = hashlib.sha256(table).hexdigest()
    require(isinstance(manifest["table_sha256"], str) and SHA256.fullmatch(manifest["table_sha256"]),
            "auxiliary table SHA-256 is invalid")
    require(manifest["table_sha256"] == digest, "auxiliary table SHA-256 does not match manifest")
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--table", type=Path, required=True)
    args = parser.parse_args()
    try:
        manifest = validate(args.manifest, args.table)
    except (ValueError, OSError) as error:
        parser.exit(2, f"{error}\n")
    print(json.dumps(manifest["record_counts"], ensure_ascii=False, sort_keys=True))


if __name__ == "__main__":
    main()
