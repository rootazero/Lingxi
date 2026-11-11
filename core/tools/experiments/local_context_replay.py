"""Offline calibration bookkeeping. Never loads a model or implements the Rust gate.

Raw inputs/outputs belong in an ignored experiment directory, never in fixtures.
"""
import argparse
import collections
import csv
import hashlib
import io
import json
from pathlib import Path

REFERENCE_HASHES = {
    "original_calibration.tsv": "3cf8718cc59cbaf0f7675a760c6b12f31889f2a2c32f58d56345944e09533da6",
    "original_track_b.tsv": "84edd7e6c90679fdf7be5daed5bd29f436cadd379ee78c0bf506922e017bcfb1",
    "calibration_pools.tsv": "e361d8825f0d40f02904231e038fd73c34f93c0695468ca427a2ad6d9ef999fd",
    "track_b_pools.tsv": "72243d05ba60b031b283009aa9a6f0925cc50d082216ba4ef8e1ab636959b04c",
    "context_ablation_input.jsonl": "1d676eeb661205cea28d8d3c4ee5e8d38611f4cf7e38770328e045610cf15409",
    "swift_context_ablation_scores.jsonl": "495882c72a961557ae6ccb71cba0a1677e2c88a5ad591d49c5cd24b959dab786",
    "track/context_ablation_input.jsonl": "767cc98a1b5827f09fa6ebcd4c6040bce0d583ad89d899cd33b0c3e6dd1cf02f",
    "track/swift_context_ablation_scores.jsonl": "855849772b1e335b578aa03f2dbb8b98d5648ad72fc355edcfcdf6818648d32c",
}
SOURCE_HASH = "eaa747de1c1aefd7b0eeab06e404f739eb21f2e14610d5d0052dad94190c3438"


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parse_pools(text: str) -> dict:
    """HEADERLESS: id, mode, context, setup, keys, gold, committed, baseline, candidates..."""
    result = {}
    for row in csv.reader(io.StringIO(text), delimiter="\t"):
        if len(row) < 9 or row[1] not in ("context", "fresh") or row[7] != row[8]:
            raise ValueError("invalid headerless pool record")
        key = (row[0], row[1])
        if key in result:
            raise ValueError("duplicate pool record")
        result[key] = dict(context=row[2], setup_text=row[3], target_keys=row[4],
                           gold=row[5], committed=row[6], candidates=row[8:])
    return result


def source_mapping(text: str, cases: list) -> list:
    records = [line for line in text.splitlines() if line and not line.startswith("#")]
    if any(len(line.split("\t")) != 3 for line in records):
        raise ValueError("source must have sentence/quanpin/xiaohe columns")
    result = []
    for case in cases:
        matches = [(index, line) for index, line in enumerate(records, 1)
                   if line.split("\t")[0].startswith(case["context"] + case["gold"])]
        if len(matches) != 1:
            raise ValueError("case does not have exactly one source record")
        index, line = matches[0]
        result.append(dict(id=case["id"], source_id=digest(line.encode()), source_row=index))
    return result


def outcome(row: dict) -> tuple:
    candidates, target = row["candidates"], row["gold"]
    winner = row["winner"] if row["winner"] is not None else 0
    baseline = bool(candidates) and candidates[0] == target
    correct = bool(candidates) and candidates[winner] == target
    changed = bool(candidates) and candidates[winner] != candidates[0]
    return baseline, correct, changed


def metrics(rows: list) -> dict:
    if not rows:
        raise ValueError("empty evaluation")
    counts = collections.Counter()
    baseline_rr, reranked_rr = 0.0, 0.0
    for row in rows:
        baseline, correct, changed = outcome(row)
        candidates, target = row["candidates"], row["gold"]
        counts.update(dict(baseline_correct=baseline, reranked_correct=correct,
                           pool_hit=target in candidates, rescues=not baseline and correct,
                           breaks=baseline and not correct, wrong_changed=changed and not correct,
                           changed=changed))
        if target in candidates:
            baseline_rr += 1 / (candidates.index(target) + 1)
            reordered = list(candidates)
            winner = row["winner"] if row["winner"] is not None else 0
            reordered.insert(0, reordered.pop(winner))
            reranked_rr += 1 / (reordered.index(target) + 1)
    return dict(counts, cases=len(rows), baseline_top1=counts["baseline_correct"] / len(rows),
                reranked_top1=counts["reranked_correct"] / len(rows),
                baseline_mrr=baseline_rr / len(rows), reranked_mrr=reranked_rr / len(rows),
                accuracy_when_changed=counts["rescues"] / counts["changed"] if counts["changed"] else None)


def bootstrap(rows: list, np) -> dict:
    if not rows:
        raise ValueError("empty bootstrap")
    groups = collections.defaultdict(list)
    for source, baseline, correct in rows:
        groups[source].append(int(correct) - int(baseline))
    ids = sorted(groups)
    sizes = np.array([len(groups[source]) for source in ids])
    gains = np.array([sum(groups[source]) for source in ids])
    draws = np.random.default_rng(20261110).multinomial(len(ids), np.full(len(ids), 1 / len(ids)), size=10000)
    paired = (draws @ gains) / (draws @ sizes)
    return dict(ci95=np.quantile(paired, [0.025, 0.975], method="linear").tolist(),
                cluster_sizes=dict(zip(ids, sizes.tolist())), seed=20261110, rounds=10000,
                numpy=np.__version__, method="paired source-cluster case-weighted percentile95 linear")


def prepare(reference: Path, source: Path, output: Path) -> None:
    """Explicit allowlist only: never discover or open sealed evaluation paths."""
    texts = {}
    for name, expected in REFERENCE_HASHES.items():
        raw = (reference / name).read_bytes()
        if digest(raw) != expected:
            raise ValueError("reference hash mismatch: " + name)
        texts[name] = raw.decode()
    raw = source.read_bytes()
    if digest(raw) != SOURCE_HASH:
        raise ValueError("source hash mismatch")
    output.mkdir(exist_ok=False)
    all_cases = []
    for label, casefile, poolfile, prefix, expected_count in [
        ("calibration", "original_calibration.tsv", "calibration_pools.tsv", "", 154),
        ("directed", "original_track_b.tsv", "track_b_pools.tsv", "track/", 26),
    ]:
        cases = list(csv.DictReader(io.StringIO(texts[casefile]), delimiter="\t"))
        if len(cases) != expected_count or len({c["id"] for c in cases}) != expected_count:
            raise ValueError("case count/identity mismatch")
        pools = parse_pools(texts[poolfile])
        inputs = {r["id"]: r for r in map(json.loads, texts[prefix + "context_ablation_input.jsonl"].splitlines())}
        for case in cases:
            full, empty = inputs[case["id"] + ":full"], inputs[case["id"] + ":empty"]
            pool = pools[(case["id"], "context")]
            if pool["candidates"] != full["candidates"] or full["candidates"] != empty["candidates"]:
                raise ValueError("reference candidate order mismatch")
            if full["context"] != case["context"] or empty["context"]:
                raise ValueError("reference context mismatch")
            # Freeze metadata only: a quantized native reference cannot be subsetted for new inputs.
            all_cases.append(dict(case, dataset=label, old_candidates=pool["candidates"],
                                  fresh_candidates=pools[(case["id"], "fresh")]["candidates"]))
    mapping = source_mapping(raw.decode(), [c for c in all_cases if c["dataset"] == "calibration"])
    sizes = collections.Counter(row["source_id"] for row in mapping)
    if len(sizes) != 92 or len(mapping) != 154:
        raise ValueError("source cluster count mismatch")
    for name, data in [("mapping.json", mapping), ("cases.json", all_cases),
                       ("mapping-freeze.json", dict(source_sha256=SOURCE_HASH, references=REFERENCE_HASHES,
                        source_schema=["sentence", "quanpin", "xiaohe"],
                        stable_id="SHA256(UTF8(full original TSV record without newline))",
                        cluster_sizes=dict(sorted(sizes.items())),
                        cluster_histogram=dict(collections.Counter(sizes.values()))))]:
        (output / name).write_text(json.dumps(data, ensure_ascii=False, sort_keys=True, indent=2) + "\n")
    print(json.dumps(dict(cases=len(all_cases), sources=len(sizes),
                          cluster_histogram=dict(collections.Counter(sizes.values())),
                          mapping_sha256=digest((output / "mapping.json").read_bytes()))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    arguments = parser.parse_args()
    prepare(arguments.reference, arguments.source, arguments.output)
