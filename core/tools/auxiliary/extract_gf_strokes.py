#!/usr/bin/env python3
"""Extract numeric stroke facts directly from the official GF 0023-2020 PDF.

Requires Poppler's pdftotext. Ignores the follow-along glyph artwork; validates all
8105 numbered UCS records against their printed stroke counts before writing.
"""

import argparse
import hashlib
import json
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from collections import defaultdict
from pathlib import Path

SOURCE = "https://www.moe.gov.cn/jyb_xwfb/moe_2082/siju/yywzxxgls/ztzl_yywzgfbz/202103/W020210318300204215237.pdf"


def page_rows(page):
    words = [(word.text or "", float(word.attrib["xMin"]), float(word.attrib["yMin"]),
              float(word.attrib["xMax"]), float(word.attrib["yMax"]))
             for word in page if word.tag.endswith("word")]
    columns = defaultdict(list)
    for text, x, y, _, bottom in words:
        if not re.fullmatch(r"\d{4}", text) or y < 140:
            continue
        codes = [word for word in words if re.fullmatch(r"[0-9A-F]{5}", word[0])
                 and abs(word[2] - y) < 2 and 20 < word[1] - x < 70]
        if len(codes) == 1:
            columns[round(x / 100)].append((int(text), codes[0][0], x, (y + bottom) / 2))
    for column in columns.values():
        column.sort(key=lambda row: row[3])
        for position, (index, ucs, x, center) in enumerate(column):
            lower = 140 if position == 0 else (center + column[position - 1][3]) / 2
            upper = 740 if position == len(column) - 1 else (center + column[position + 1][3]) / 2
            band = [word for word in words if lower < (word[2] + word[4]) / 2 < upper]
            digits = sorted((word for word in band if re.fullmatch(r"[1-5]", word[0])
                             and x - 115 < word[1] < x - 5), key=lambda word: (round(word[2] / 3), word[1]))
            counts = []
            for word in band:
                if not x - 155 < word[1] < x - 110:
                    continue
                if re.fullmatch(r"\d+画", word[0]):
                    counts.append(int(word[0][:-1]))
                if re.fullmatch(r"\d+", word[0]) and any(label[0] == "画" and abs(label[2] - word[2]) < 2
                                                          and 0 < label[1] - word[1] < 25 for label in band):
                    counts.append(int(word[0]))
            value = "".join(word[0] for word in digits)
            if len(counts) != 1 or counts[0] != len(value):
                raise ValueError(f"record {index:04d} U+{ucs}: extracted {len(value)} strokes; printed counts {counts}")
            yield index, chr(int(ucs, 16)), value


def extract(bbox):
    records = {}
    for _, page in ET.iterparse(bbox, events=["end"]):
        if not page.tag.endswith("page"):
            continue
        for index, char, value in page_rows(page):
            if index in records:
                raise ValueError(f"duplicate GF record {index:04d}")
            records[index] = (char, value)
        page.clear()
    if set(records) != set(range(1, 8106)) or len({char for char, _ in records.values()}) != 8105:
        raise ValueError(f"expected unique GF records 0001..8105, found {len(records)}")
    return [records[index] for index in range(1, 8106)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pdf", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--characters", type=Path, required=True)
    parser.add_argument("--provenance", type=Path, required=True)
    args = parser.parse_args()
    if not args.pdf.read_bytes().startswith(b"%PDF-"):
        parser.error("input is not a PDF")
    try:
        with tempfile.TemporaryDirectory() as directory:
            bbox = Path(directory) / "gf-bbox.html"
            subprocess.run(["pdftotext", "-bbox", str(args.pdf), str(bbox)], check=True, capture_output=True)
            records = extract(bbox)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(2, f"{error}\n")
    for output in [args.output, args.characters, args.provenance]:
        output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text("".join(f"{char}\t{value}\n" for char, value in records), encoding="utf-8")
    args.characters.write_text("".join(f"{char}\n" for char, _ in records), encoding="utf-8")
    provenance = {"standard": "GF0023-2020", "source_url": SOURCE,
                  "pdf_sha256": hashlib.sha256(args.pdf.read_bytes()).hexdigest(),
                  "records": len(records), "method": "numeric UCS/sequence/count text-layer extraction; no glyph artwork"}
    args.provenance.write_text(json.dumps(provenance, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(provenance, ensure_ascii=False))


if __name__ == "__main__":
    main()
