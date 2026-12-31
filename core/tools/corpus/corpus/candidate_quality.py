"""Compare two cold eval reports against a frozen, source-specific cluster map."""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import random


def sign_flip(deltas, *, seed):
    """One-sided tail for cluster-level paired-label exchangeability."""
    observed = sum(deltas)
    magnitudes = [abs(delta) for delta in deltas if delta]
    if len(magnitudes) <= 20:
        counts = Counter({0: 1})
        for magnitude in magnitudes:
            next_counts = Counter()
            for total, count in counts.items():
                next_counts[total + magnitude] += count
                next_counts[total - magnitude] += count
            counts = next_counts
        return sum(count for total, count in counts.items() if total >= observed) / (2 ** len(magnitudes))
    rng = random.Random(seed)
    hits = sum(sum(value if rng.getrandbits(1) else -value for value in magnitudes) >= observed
               for _ in range(99_999))
    return (hits + 1) / 100_000


def _index(rows):
    indexed = {}
    for row in rows:
        index = row["data_row"]
        if type(index) is not int or index < 1 or index in indexed:
            raise ValueError(f"invalid or duplicate data_row {index}")
        indexed[index] = row
    return indexed


def _cold_rows(report):
    passes = report["passes"]
    if (report["schema_version"] != 1 or report["learning_mode"] != "none"
            or len(passes) != 1 or passes[0]["kind"] != "eval"):
        raise ValueError("expected one cold v1 eval pass")
    return _index(passes[0]["cases"])


def _score(row, auxiliary, metric):
    if row["status"] == "skipped":
        return None
    if row["status"] != "evaluated":
        raise ValueError(f"unknown row status {row['status']}")
    if metric == "top1":
        if auxiliary is not None:
            return None
        if type(row["exact"]) is not bool:
            raise ValueError("evaluated row must have an exact result")
        return int(row["exact"])
    if auxiliary is None or auxiliary["status"] in ("missing_resource", "not_entered"):
        return None
    if auxiliary["status"] not in ("filtered", "zero_results"):
        raise ValueError(f"unknown auxiliary status {auxiliary['status']}")
    rank = auxiliary["target_rank"]
    if rank is not None and (type(rank) is not int or rank < 1 or auxiliary["status"] != "filtered"):
        raise ValueError("invalid auxiliary target rank")
    return int(rank is not None)


def _summarize(rows, seed):
    clusters = defaultdict(lambda: [0, 0])
    wins = losses = baseline = candidate = 0
    for cluster, before, after in rows:
        baseline += before
        candidate += after
        wins += after > before
        losses += after < before
        clusters[cluster][0] += after - before
        clusters[cluster][1] += 1
    paired = list(clusters.values())
    rng = random.Random(seed)
    bootstrap = []
    for _ in range(10_000):
        sampled = rng.choices(paired, k=len(paired))
        delta, count = map(sum, zip(*sampled))
        bootstrap.append(delta / count)
    bootstrap.sort()
    deltas = [delta for delta, _ in paired]
    count = len(rows)
    return {
        "rows": count, "wins": wins, "losses": losses, "both_correct": baseline - losses,
        "both_wrong": count - baseline - wins,
        "baseline_rate": baseline / count, "candidate_rate": candidate / count,
        "delta": (candidate - baseline) / count,
        "clusters": len(paired), "nonzero_clusters": sum(delta != 0 for delta in deltas),
        "delta_ci95": [bootstrap[249], bootstrap[9749]], "one_sided_p": sign_flip(deltas, seed=seed),
    }


def _paired_rows(baseline, candidate, *, mapping=None):
    if candidate["scheme"] != baseline["scheme"]:
        raise ValueError("reports must use the same scheme")
    left, right = _cold_rows(baseline), _cold_rows(candidate)
    if left.keys() != right.keys() or (mapping is not None and left.keys() != mapping.keys()):
        raise ValueError("report rows must exactly match one another and the frozen map")
    identity = ("reference", "typed_keys", "status", "reason", "ref_chars")
    for index in sorted(left):
        before, after = left[index], right[index]
        if any(before[key] != after[key] for key in identity):
            raise ValueError(f"row {index}: input identity differs")
        yield index, before, after


def _check_totals(report):
    evaluation = report["passes"][0]
    totals = evaluation["totals"]
    counts = dict(evaluated=0, skipped=0, exact=0, matched=0, ref_chars=0)
    for row in evaluation["cases"]:
        if row["status"] == "skipped":
            if row["reason"] != "max_keys":
                raise ValueError("unexpected skip reason")
            counts["skipped"] += 1
            continue
        counts["evaluated"] += 1
        counts["exact"] += _score(row, None, "top1")
        counts["matched"] += row["matched"]
        counts["ref_chars"] += row["ref_chars"]
    if not counts["evaluated"] or any(
        type(totals[key]) is not int or totals[key] != value for key, value in counts.items()
    ):
        raise ValueError("empty evaluation or totals differ from cases")
    return counts


def ablation_delta(baseline, candidate):
    """Compare cold dictionary variants without exporting input or candidate text."""
    if not baseline["set_sha256"] or any(baseline[k] != candidate[k] for k in ("set_sha256", "engine_config")):
        raise ValueError("set digest or engine configuration differs")
    changes = []
    for index, before, after in _paired_rows(baseline, candidate):
        if (before["physical_line"] != after["physical_line"]
                or before.get("canonical_keys") != after.get("canonical_keys")):
            raise ValueError(f"row {index}: source line or canonical keys differ")
        if before["status"] == "skipped":
            continue
        if before["hypothesis"] == after["hypothesis"]:
            if any(before[k] != after[k] for k in ("exact", "matched")):
                raise ValueError(f"row {index}: same output scored differently")
            continue
        changes.append(dict(data_row=index, line=before["physical_line"], chars=before["ref_chars"],
                            before=before["matched"], after=after["matched"],
                            delta_top1=int(after["exact"]) - int(before["exact"]),
                            delta_chars=after["matched"] - before["matched"]))
    left, right = _check_totals(baseline), _check_totals(candidate)
    return dict(**right, changed=len(changes), changes=changes,
                regressions=[r for r in changes if r["delta_top1"] < 0 or r["delta_chars"] < 0],
                wins=sum(r["delta_top1"] > 0 for r in changes),
                losses=sum(r["delta_top1"] < 0 for r in changes),
                positive=sum(max(0, r["delta_chars"]) for r in changes),
                negative=sum(max(0, -r["delta_chars"]) for r in changes),
                delta_top1=right["exact"] - left["exact"], delta_chars=right["matched"] - left["matched"])


def compare(baseline, candidate, mapping, *, seed, metric="top1"):
    scheme = baseline["scheme"]
    if metric not in ("top1", "auxiliary"):
        raise ValueError(f"unknown metric {metric}")
    groups = defaultdict(list)
    excluded = 0
    matched = [0, 0]
    reference_chars = 0
    for index, before, after in _paired_rows(baseline, candidate, mapping=mapping):
        expected = mapping[index]
        if not expected["bucket"] or not expected["cluster_id"]:
            raise ValueError(f"row {index}: expected cluster and bucket")
        aux = [row.get("diagnostics", {}).get("auxiliary") for row in (before, after)]
        codes = [item["code"] if item is not None else None for item in aux]
        if before["status"] != "skipped" and codes != [expected.get("auxiliary_code")] * 2:
            raise ValueError(f"row {index}: auxiliary input identity differs")
        scores = [_score(row, item, metric) for row, item in zip((before, after), aux)]
        if (scores[0] is None) != (scores[1] is None):
            raise ValueError(f"row {index}: eligibility differs")
        if scores[0] is None:
            excluded += 1
            continue
        groups[expected["bucket"]].append((expected["cluster_id"], *scores))
        if metric == "top1":
            reference_chars += before["ref_chars"]
            for side, row in enumerate((before, after)):
                matched[side] += row["matched"]
    return {
        "scheme": scheme, "metric": metric, "seed": seed, "excluded": excluded,
        "buckets": {key: _summarize(value, seed) for key, value in groups.items()},
        "character_accuracy": {"baseline_matched": matched[0], "candidate_matched": matched[1],
                               "ref_chars": reference_chars} if metric == "top1" else None,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--metric", choices=["top1", "auxiliary"], default="top1")
    parser.add_argument("--seed", type=int, required=True)
    options = parser.parse_args()
    try:
        baseline, candidate, manifest = (json.loads(path.read_bytes()) for path in
                                         (options.baseline, options.candidate, options.manifest))
        expected = manifest["set_sha256"]
        if not isinstance(expected, str) or len(expected) != 64 or any(c not in "0123456789abcdef" for c in expected):
            raise ValueError("frozen set_sha256 must be a lowercase SHA-256 digest")
        for report in (baseline, candidate):
            if report.get("set_sha256") != expected:
                raise ValueError("report set digest missing or differs from frozen SHA-256")
        result = compare(baseline, candidate, _index(manifest["rows"]), seed=options.seed, metric=options.metric)
        result["source_set_id"] = manifest["source_set_id"]
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.error(str(error))
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
