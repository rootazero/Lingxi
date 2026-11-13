#!/usr/bin/env python3
"""Build an attributed stroke auxiliary table from independently obtained sources.

No network access. CNS sequence and mapping files are extracted from the official
Properties.zip / MapingTables.zip. Mainland input is UTF-8 `character<TAB>12345`.
The required-mainland list must contain the complete GF 0023-2020 character set.
"""

import argparse
import hashlib
import json
import re
from pathlib import Path

CNS_URL = "https://data.gov.tw/dataset/5961"
GF_URL = "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf"
LETTERS = str.maketrans("12345", "hspnz")
CNS_KEY = re.compile(r"[0-9A-Fa-f]+-[0-9A-Fa-f]{4}")


def rows(path):
    for number, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
        if line.strip() and not line.lstrip().startswith("#"):
            yield number, line.split("\t")


def han(char):
    value = ord(char)
    return (0x3400 <= value <= 0x4DBF or 0x4E00 <= value <= 0x9FFF
            or 0xF900 <= value <= 0xFAFF or 0x20000 <= value <= 0x323AF)


def sequence(value, path, line):
    if not value or any(char not in "12345" for char in value):
        raise ValueError(f"{path}:{line}: expected a complete 1-5 stroke sequence")
    return value


def mainland_rows(path):
    result = {}
    for number, fields in rows(path):
        if len(fields) != 2 or len(fields[0]) != 1 or not han(fields[0]):
            raise ValueError(f"{path}:{number}: expected Han character<TAB>stroke sequence")
        char, value = fields
        value = sequence(value, path, number)
        if char in result and result[char] != value:
            raise ValueError(f"{path}:{number}: conflicting mainland sequence for {char}")
        result[char] = value
    return result


def build(cns_sequence, cns_maps, mainland, required, minimum=8105):
    required_chars = set(required.read_text(encoding="utf-8-sig").split())
    if len(required_chars) < minimum or any(len(char) != 1 or not han(char) for char in required_chars):
        raise ValueError(f"required mainland list must contain at least {minimum} unique Han characters")
    prc = mainland_rows(mainland)
    missing = required_chars - prc.keys()
    if missing:
        raise ValueError(f"mainland coverage incomplete: {len(missing)} missing; sample {''.join(sorted(missing)[:16])}")
    mapping = {}
    for path in cns_maps:
        for number, fields in rows(path):
            if len(fields) != 2 or not CNS_KEY.fullmatch(fields[0]):
                raise ValueError(f"{path}:{number}: malformed CNS-to-Unicode mapping")
            char = chr(int(fields[1], 16))
            if han(char):
                mapping.setdefault(fields[0].upper(), set()).add(char)
    cns = {}
    for number, fields in rows(cns_sequence):
        if len(fields) != 2 or not CNS_KEY.fullmatch(fields[0]):
            raise ValueError(f"{cns_sequence}:{number}: malformed CNS sequence row")
        value = sequence(fields[1], cns_sequence, number)
        for char in mapping.get(fields[0].upper(), ()):
            cns.setdefault(char, set()).add(value)
    # Ambiguous glyph mappings cannot silently choose a regional stroke order.
    ambiguous = {char for char, values in cns.items() if len(values) != 1}
    values = {char: next(iter(strokes)) for char, strokes in cns.items() if char not in ambiguous}
    values.update(prc)
    codes = {char: ((value[:4] + value[-1]) if len(value) > 5 else value).translate(LETTERS)
             for char, value in values.items()}
    # Every regional disagreement remains inspectable even when compression hides it.
    regional_differences = {}
    for char in sorted(prc.keys() & cns.keys()):
        if prc[char] in cns[char]:
            continue
        cns_codes = sorted({((value[:4] + value[-1]) if len(value) > 5 else value).translate(LETTERS)
                            for value in cns[char]})
        regional_differences[char] = {
            "gf_sequence": prc[char], "cns_sequences": sorted(cns[char]),
            "gf_code": codes[char], "cns_codes": cns_codes,
            "code_differs": codes[char] not in cns_codes,
        }
    provenance = {char: "GF0023-2020" if char in prc else "CNS11643" for char in codes}
    files = [cns_sequence, *cns_maps, mainland, required]
    manifest = {
        "schema_version": 1,
        "id": "builtin-strokes",
        "display_name": "Lingxi 内置笔画",
        "compatibility": "none",
        "format": "lingxi-aux-tsv-v1",
        "word_rule": "stroke",
        "source_kind": "bundled",
        "source_name": "aux-strokes.tsv",
        "redistribution": "bundled_audited",
        "license_evidence": "CNS11643:OFL-1.1;GF0023-2020:source-fact",
        "source_urls": [CNS_URL, GF_URL],
        "cns_license": "OFL-1.1", "mainland_basis": "GF0023-2020",
        "sources": [{"name": path.name, "sha256": hashlib.sha256(path.read_bytes()).hexdigest()} for path in files],
        "counts": {"coded": len(codes), "mainland": len(prc), "required_mainland": len(required_chars),
                   "missing_mainland": len(missing), "cns_supplement": len(codes.keys() - prc.keys()),
                   "ambiguous_cns_omitted": len(ambiguous - prc.keys()),
                   "regional_overlap": len(prc.keys() & cns.keys()),
                   "regional_sequence_differences": len(regional_differences),
                   "regional_code_differences": sum(row["code_differs"] for row in regional_differences.values())},
        "record_counts": {"read": len(codes), "usable": len(codes), "skipped": 0},
        "regional_differences": regional_differences,
        "characters": provenance,
    }
    return codes, manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cns-sequence", type=Path, required=True)
    parser.add_argument("--cns-map", type=Path, action="append", required=True)
    parser.add_argument("--mainland", type=Path, required=True)
    parser.add_argument("--required-mainland", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, required=True)
    args = parser.parse_args()
    try:
        codes, manifest = build(args.cns_sequence, args.cns_map, args.mainland, args.required_mainland)
    except (ValueError, OSError) as error:
        parser.exit(2, f"{error}\n")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.manifest.parent.mkdir(parents=True, exist_ok=True)
    content = "# Lingxi stroke auxiliary table; word-rule=stroke\n" + "".join(f"{char}\t{codes[char]}\n" for char in sorted(codes))
    manifest["table_sha256"] = hashlib.sha256(content.encode("utf-8")).hexdigest()
    args.output.write_text(content, encoding="utf-8")
    args.manifest.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(manifest["counts"], ensure_ascii=False, sort_keys=True))


if __name__ == "__main__":
    main()
