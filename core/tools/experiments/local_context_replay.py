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

# Frozen L2 typing history corpus: the same window rule the Rust production path applies.
CORPUS_MAX_SEGMENTS = 8
CORPUS_MAX_BYTES = 512
CORPUS_MAX_SCALARS = 64
CORPUS_CATEGORIES = ("candidate_absent", "strict_preview_absent", "model_unknown_character", "semantic")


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


def load_corpus(path: Path) -> list:
    """Reads a frozen corpus file: one JSON record per line."""
    records = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError as error:
            raise ValueError(f"{path.name}:{number} is not json: {error}") from error
    return records


def request_window(segments: list, max_segments: int = CORPUS_MAX_SEGMENTS,
                   max_bytes: int = CORPUS_MAX_BYTES) -> list:
    """Newest segments first, whole segments only, chronological order in the result."""
    kept = []
    total = 0
    for segment in reversed(segments):
        size = len(segment["text"].encode("utf-8"))
        if len(kept) >= max_segments or total + size > max_bytes:
            break
        kept.append(segment)
        total += size
    kept.reverse()
    return kept


def model_window(segments: list, prefix: str = "") -> str | None:
    """The frozen model input: bounded window plus selected prefix, last 64 scalars."""
    joined = "".join(segment["text"] for segment in request_window(segments)) + prefix
    window = joined[-CORPUS_MAX_SCALARS:]
    return None if not window.strip() else window


def corpus_problems(records: list) -> list:
    """Re-derives every frozen window and checks the label hygiene of the corpus."""
    problems = []
    for record in records:
        identifier = record.get("id", "<no id>")
        if record.get("kind") not in ("case", "window"):
            problems.append(f"{identifier}: unknown kind {record.get('kind')}")
            continue
        expected = model_window(record.get("segments", []), record.get("selected_prefix", ""))
        if expected != record.get("expected_context"):
            problems.append(f"{identifier}: frozen window does not match the window rule")
        bounded = record.get("bounded_segments")
        if bounded is None:
            problems.append(f"{identifier}: missing bounded segments")
        elif bounded != request_window(record.get("segments", [])):
            problems.append(f"{identifier}: frozen bounded segments do not match the window rule")
        if record.get("kind") != "case":
            continue
        target = record.get("target")
        official = record.get("l1_frame_candidates", [])
        controlled = record.get("controlled_l1_frame_candidates", [])
        category = record.get("category")
        if category not in CORPUS_CATEGORIES:
            problems.append(f"{identifier}: unknown category {category}")
        elif category == "candidate_absent":
            if target in official:
                problems.append(f"{identifier}: target must be absent from the official frame")
            if record.get("target_in_dictionary") is not False:
                problems.append(f"{identifier}: target must be absent from the official dictionary")
            if record.get("controlled_target_in_dictionary") is not True:
                problems.append(f"{identifier}: controlled dictionary must carry the target")
            if target not in controlled:
                problems.append(f"{identifier}: controlled frame must carry the target")
        elif category == "strict_preview_absent":
            if record.get("target_in_dictionary") is not True:
                problems.append(f"{identifier}: target must exist in the official dictionary")
            if target in official or target in controlled:
                problems.append(f"{identifier}: target must be absent from both preview frames")
        elif category == "semantic":
            if record.get("target_in_dictionary") is not True:
                problems.append(f"{identifier}: target must exist in the official dictionary")
            if not official or official[0] != target:
                problems.append(f"{identifier}: target must lead the official frame")
        elif category == "model_unknown_character":
            if record.get("target_in_dictionary") is not True:
                problems.append(f"{identifier}: target must exist in the official dictionary")
        text = "".join(segment["text"] for segment in record.get("segments", []))
        text += "".join(segment["text"] for segment in record.get("long_term_segments", []))
        text += record.get("expected_context") or ""
        if target and target in text:
            problems.append(f"{identifier}: the model input leaks the target")
    return problems


def corpus_report(dev: list, heldout: list) -> dict:
    """Counts by category, scheme and cluster plus the split hygiene of the corpus."""
    def clusters(records):
        return {record.get("cluster") for record in records}

    def counts(records):
        cases = [record for record in records if record.get("kind") == "case"]
        return dict(
            records=len(records),
            cases=len(cases),
            windows=len(records) - len(cases),
            categories=dict(sorted(collections.Counter(record.get("category") for record in cases).items())),
            schemes=dict(sorted(collections.Counter(record.get("scheme") for record in cases).items())),
            clusters=sorted(cluster for cluster in clusters(records) if cluster),
        )

    shared = sorted(clusters(dev) & clusters(heldout))
    return dict(dev=counts(dev), heldout=counts(heldout), shared_clusters=shared)


def check_corpus(directory: Path) -> tuple:
    """Checks a corpus directory against its manifest and the frozen window rule."""
    problems = []
    manifest_path = directory / "manifest.json"
    if not manifest_path.exists():
        return [f"missing manifest: {manifest_path}"], {}
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    corpus = {}
    for entry in manifest.get("corpus", []):
        path = directory / entry["file"]
        if not path.exists():
            problems.append(f"missing corpus file: {path}")
            continue
        raw = path.read_bytes()
        if digest(raw) != entry.get("sha256"):
            problems.append(f"{entry['file']}: sha256 does not match the manifest")
        corpus[entry["file"]] = load_corpus(path)
    for name, records in corpus.items():
        problems.extend(f"{name}: {problem}" for problem in corpus_problems(records))
    dev = corpus.get("dev.jsonl", [])
    heldout = corpus.get("heldout.jsonl", [])
    report = corpus_report(dev, heldout)
    if report.get("shared_clusters"):
        problems.append("dev and heldout share a cluster")
    return problems, report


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
    parser.add_argument("reference", type=Path, nargs="?")
    parser.add_argument("source", type=Path, nargs="?")
    parser.add_argument("output", type=Path, nargs="?")
    parser.add_argument("--check-corpus", type=Path, default=None)
    arguments = parser.parse_args()
    if arguments.check_corpus is not None:
        problems, report = check_corpus(arguments.check_corpus)
        print(json.dumps(report, ensure_ascii=False, sort_keys=True, indent=2))
        for problem in problems:
            print("corpus problem: " + problem)
        raise SystemExit(1 if problems else 0)
    if arguments.reference is None or arguments.source is None or arguments.output is None:
        parser.error("reference, source and output are required")
    prepare(arguments.reference, arguments.source, arguments.output)
