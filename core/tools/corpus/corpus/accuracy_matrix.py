"""Freeze preassigned source groups before tuning. Never fill an empty holdout."""

import argparse
from collections import Counter
from hashlib import sha256
from itertools import product
import json
from pathlib import Path
import re
import unicodedata

from corpus import candidate_quality


SCHEMES = (
    "quanpin",
    "xiaohe",
    "ziranma",
    "microsoft",
    "sogou",
    "abc",
    "jiajia",
    "ziguang",
)
DICTIONARIES = ("base", "base+domain")
BUCKETS = ("name", "phrase", "homophone")
SPLITS = ("development", "acceptance")


def _digest(value):
    data = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return sha256(data.encode()).hexdigest()


def freeze(rows: list[dict], seed: int) -> dict:
    """Validate joint provenance, then project every sample across all configurations.

    Transcriptions share their original source_group. document_sha256 identifies
    the original document even when imported under different source names.
    Sorted sample IDs define one-based data_row values for candidate_quality.compare.
    The seed is for the paired evaluation, never for reassigning reported cases.
    """
    samples = {}
    owners = {}
    document_sources = {}
    examples = set()
    counts = Counter()
    for row in rows:
        for key in ("id", "source_group", "document_sha256", "text"):
            if (
                not isinstance(row.get(key), str)
                or not row[key].strip()
                or row[key] != row[key].strip()
            ):
                raise ValueError(f"invalid {key}")
        split, bucket = row.get("split"), row.get("bucket")
        if split not in SPLITS or bucket not in BUCKETS:
            raise ValueError("unknown split or bucket")
        if row["id"] in samples or not re.fullmatch(
            "[0-9a-f]{64}", row["document_sha256"]
        ):
            raise ValueError("duplicate id or invalid document digest")
        if not isinstance(row.get("reported"), bool) or (
            row["reported"] and split != "development"
        ):
            raise ValueError("reported cases belong only to development")
        syllables = row.get("syllables")
        if (
            not isinstance(syllables, list)
            or not syllables
            or not all(
                isinstance(s, str) and re.fullmatch("[a-z]+", s) for s in syllables
            )
        ):
            raise ValueError("invalid syllables")
        group = unicodedata.normalize("NFKC", row["source_group"])
        document = row["document_sha256"]
        text = unicodedata.normalize("NFKC", row["text"])
        if document_sources.setdefault(document, group) != group:
            raise ValueError("document belongs to conflicting source groups")
        example = (document, text, tuple(syllables))
        if example in examples:
            raise ValueError("duplicate text and reading in one document")
        examples.add(example)
        for key, value in (("source_group", group), ("text", text)):
            if owners.setdefault((key, value), split) != split:
                raise ValueError(f"{key} overlaps development and acceptance")
        samples[row["id"]] = {
            "id": row["id"],
            "source_group": row["source_group"],
            "cluster_id": group,
            "split": split,
            "bucket": bucket,
            "sha256": _digest(row),
        }
        counts[bucket, split] += 1

    scripts = (Path(__file__), Path(candidate_quality.__file__))
    manifest = {
        "seed": seed,
        "scripts": {
            path.name: sha256(path.read_bytes()).hexdigest() for path in scripts
        },
        "samples": [
            {"data_row": index, **samples[key]}
            for index, key in enumerate(sorted(samples), start=1)
        ],
        "matrix": [
            {
                "scheme": scheme,
                "dictionary": dictionary,
                "bucket": bucket,
                **{split: counts[bucket, split] for split in SPLITS},
            }
            for scheme, dictionary, bucket in product(SCHEMES, DICTIONARIES, BUCKETS)
        ],
    }
    return {**manifest, "sha256": _digest(manifest)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("rows", type=Path, help="JSON array of source-labelled samples")
    parser.add_argument("--seed", required=True, type=int)
    args = parser.parse_args()
    print(
        json.dumps(
            freeze(json.loads(args.rows.read_text(encoding="utf-8")), args.seed),
            indent=2,
        )
    )
