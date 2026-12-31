"""Freeze preassigned source groups before tuning. Never fill an empty holdout."""

import argparse
from collections import Counter
from hashlib import sha256
from itertools import product
import json
from pathlib import Path
import re
import subprocess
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


def _eval_report(root, group, config, dataset, scheme, lingxi, corpus):
    directory = root / group
    report = directory / "eval" / f"{config}-{dataset}-{scheme}.json"
    filename = "hand-200.tsv" if dataset == "hand" else f"heldout-{dataset}.tsv"
    if lingxi is not None:
        report.parent.mkdir(parents=True, exist_ok=True)
        if report.exists():
            raise FileExistsError(report)
        hand = Path(__file__).resolve().parents[3] / "assets/eval"
        source = (hand if dataset == "hand" else corpus) / filename
        args = [lingxi, "eval", "--dict", directory / "out/base.lx", "--set", source,
                "--scheme", scheme, "--report-json", report]
        if config == "both":
            args.extend(["--domain", directory / "out/domain.lx"])
        if scheme not in SCHEMES[:2]:
            args.extend(["--canonical-keys", "--readings", source.with_suffix(".readings.json")])
        subprocess.run(args, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    value = json.loads(report.read_bytes())
    if Path(value["set"]).name != filename:
        raise ValueError(f"unexpected dataset in {report.name}")
    if value["scheme"] != scheme or bool(value["domain"]) != (config == "both"):
        raise ValueError(f"unexpected scheme or dictionary configuration in {report.name}")
    expected = {"dict": directory / "out/base.lx"}
    if config == "both":
        expected["domain"] = directory / "out/domain.lx"
    for key, path in expected.items():
        if not isinstance(value.get(key), str) or Path(value[key]).resolve() != path.resolve():
            raise ValueError(f"unexpected {key} dictionary path in {report}")
    return value


def ablation(root, *, lingxi=None, corpus=None):
    """Read four groups of eval JSONs. Run eval first only with explicit local inputs."""
    if (lingxi is None) != (corpus is None):
        raise ValueError("supply both --lingxi and --corpus to run eval")
    results = []
    for dataset, config in product(("hand", "wiki", "lccc"), ("base", "both")):
        # Held-out TSVs have keys only for quanpin and xiaohe.
        for scheme in SCHEMES if dataset == "hand" else SCHEMES[:2]:
            for group in ("control", "name", "work", "both"):
                report = _eval_report(root, group, config, dataset, scheme, lingxi, corpus)
                if group == "control":
                    baseline = report
                results.append(dict(group=group, config=config, dataset=dataset, scheme=scheme,
                                    **candidate_quality.ablation_delta(baseline, report)))
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("rows", nargs="?", type=Path, help="JSON array of source-labelled samples")
    inputs.add_argument("--ablation", type=Path, help="compare control/name/work/both eval directories")
    parser.add_argument("--seed", type=int)
    parser.add_argument("--lingxi", type=Path, help="run a local eval binary before comparison")
    parser.add_argument("--corpus", type=Path, help="directory with heldout-wiki.tsv and heldout-lccc.tsv")
    args = parser.parse_args()
    if args.ablation is not None:
        if args.seed is not None:
            parser.error("--seed applies only to freezing rows")
        result = ablation(args.ablation, lingxi=args.lingxi, corpus=args.corpus)
    else:
        if args.seed is None or args.lingxi is not None or args.corpus is not None:
            parser.error("freezing rows requires --seed and no eval inputs")
        result = freeze(json.loads(args.rows.read_text(encoding="utf-8")), args.seed)
    print(json.dumps(result, indent=2))
