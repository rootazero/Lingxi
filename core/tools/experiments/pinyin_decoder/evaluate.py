"""Evaluate fixed splits. Only replay receives reference text, never the decoder."""

import argparse
import hashlib
import heapq
import json
import os
import subprocess
import time
from collections import Counter, defaultdict
from dataclasses import asdict, dataclass
from pathlib import Path

import numpy as np

from export import Decoder, PACKAGE
from prepare import CORE, DATA, DEV_SHA, OUT, SEED, pairs, sha256

BUCKETS = ((2, 4), (5, 8), (9, 16), (17, 32))
VOCAB = OUT / "replay.tsv"
REPLAY = OUT / "replay.log"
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


def bucket(text):
    return next(f"{lo}-{hi}" for lo, hi in BUCKETS if lo <= len(text) <= hi)


@dataclass
class Metrics:
    characters: int = 0
    correct: int = 0
    sentences: int = 0
    top1: int = 0
    top2: int = 0
    rejected: int = 0

    def add(self, target, candidates):
        first = candidates[0][0] if candidates else ""
        self.characters += len(target)
        self.correct += sum(a == b for a, b in zip(target, first))
        self.sentences += 1
        self.top1 += first == target
        self.top2 += target in dict(candidates[:2])
        self.rejected += not candidates

    def report(self):
        def rate(n, d):
            return round(100 * n / d, 4) if d else None

        return dict(
            **asdict(self),
            char_pct=rate(self.correct, self.characters),
            top1_pct=rate(self.top1, self.sentences),
            top2_pct=rate(self.top2, self.sentences),
        )


def read_replay(lines, count, scheme="quanpin", dictionary="base+domain"):
    ranks = {}
    for line in lines:
        if not line.startswith("ACCURACY "):
            continue
        row = json.loads(line[9:])
        if (row["scheme"], row["dictionary"], row["mode"]) != (
            scheme,
            dictionary,
            "cold",
        ):
            continue
        index = int(row["case"].removeprefix("row-"))
        rank = row["initial_rank"]
        if (
            index in ranks
            or not row["retype_matches"]
            or rank != row["retyped_rank"]
            or row["page_starts"] != list(range(0, max(1, row["visited"]), 3))
            or (rank is not None and not 1 <= rank <= row["visited"])
        ):
            raise ValueError("invalid page walk")
        ranks[index] = rank
    if set(ranks) != set(range(1, count + 1)):
        raise ValueError("incomplete replay")
    return ranks


def select_replay(rows):
    # The archive fixture replays all schemes. Never count truncated input as a pool miss.
    eligible = defaultdict(list)
    for _, text, reading in rows:
        if len(reading.replace(" ", "")) <= 48 and 2 * len(text) <= 48:
            key = hashlib.sha256(f"{SEED}:{text}".encode()).digest()
            eligible[bucket(text)].append((key, text, reading))
    return [
        (text, reading)
        for values in eligible.values()
        for _, text, reading in heapq.nsmallest(48, values)
    ]


def replay():
    root = Path(os.environ["LINGXI_ACCURACY_DICT"])
    manifest = json.loads((root / "manifest.json").read_text())
    if manifest["release_id"] != "2026.12.27.1":
        raise ValueError("unexpected dictionary release")
    for name in ("base.lx", "domain.lx"):
        (record,) = [r for r in manifest["resources"] if r["filename"] == name]
        if sha256(root / name) != record["sha256"]:
            raise ValueError("archive mismatch")
    sample = select_replay(pairs("sealed"))
    VOCAB.write_text("".join(f"{text}\t{reading}\t1\n" for text, reading in sample))
    print(
        "selected",
        Counter(bucket(text) for text, _ in sample),
        sha256(VOCAB),
        flush=True,
    )
    command = """set -e
source target/accuracy/env.sh
lingxi_guarded_cargo test --release --locked --offline -p ffi --test dictionary_accuracy -- --ignored --exact ablation::selectable --nocapture"""
    with REPLAY.open("w") as stream:
        subprocess.run(
            ["bash", "-c", command],
            cwd=CORE.parent,
            check=True,
            stdout=stream,
            stderr=subprocess.STDOUT,
            env={**os.environ, "LINGXI_ACCURACY_VOCAB": str(VOCAB)},
        )
    with REPLAY.open() as stream:
        read_replay(stream, len(sample))
    (OUT / "replay.json").write_text(
        json.dumps(
            dict(
                vocab=sha256(VOCAB),
                log=sha256(REPLAY),
                archive=sha256(root / "manifest.json"),
            )
        )
    )


def pool_ranks():
    audit = json.loads((OUT / "replay.json").read_text())
    if audit["vocab"] != sha256(VOCAB) or audit["log"] != sha256(REPLAY):
        raise ValueError("replay artifacts changed")
    sample = select_replay(pairs("sealed"))
    if VOCAB.read_text() != "".join(
        f"{text}\t{reading}\t1\n" for text, reading in sample
    ):
        raise ValueError("sample mismatch")
    subsets = defaultdict(dict)
    for dictionary in ("base", "base+domain"):
        for scheme in SCHEMES:
            with REPLAY.open() as stream:
                ranks = read_replay(stream, len(sample), scheme, dictionary)
            for i, (text, _) in enumerate(sample, start=1):
                subsets[text][f"{dictionary}/{scheme}"] = ranks[i]
    return subsets


def evaluate(decoder, split):
    ranks = pool_ranks() if split == "sealed" else {}
    metrics = defaultdict(Metrics)
    pools = defaultdict(Metrics)
    l1 = defaultdict(Counter)
    for _, text, reading in pairs(split):
        candidates = decoder.decode(reading.split(), 2)
        for key in ("all", bucket(text)):
            metrics[key].add(text, candidates)
        for mode, rank in ranks.get(text, {}).items():
            l1[mode]["sentences"] += 1
            l1[mode]["top1"] += rank == 1
            l1[mode]["present"] += rank is not None
            if rank is None:
                pools[mode].add(text, candidates)
                if mode == "base+domain/quanpin":
                    pools[f"{mode}/{bucket(text)}"].add(text, candidates)
    return dict(
        model={k: v.report() for k, v in metrics.items()},
        l1=l1,
        absent={k: v.report() for k, v in pools.items()},
    )


def benchmark(decoder):
    results = {}
    for n in (2, 8, 17, 32):
        keys = list(dict.fromkeys(s for _, s in decoder.chars))[:n]
        ids = np.asarray([keys], dtype=np.int64)
        inputs = {"syllables": ids}
        spelling = [next(s for s, i in decoder.ids.items() if i == k) for k in keys]
        for stage, run in [
            ("ort", lambda: decoder.session.run(["scores"], inputs)),
            ("decode", lambda: decoder.decode(spelling, 2)),
        ]:
            timings = []
            for i in range(1050):
                start = time.perf_counter_ns()
                result = run()
                elapsed = time.perf_counter_ns() - start
                if not result:
                    raise ValueError("benchmark produced no output")
                if i >= 50:
                    timings.append(elapsed / 1e6)
            results[f"{stage}/{n}"] = dict(
                zip(
                    ("p50", "p95", "p99"), np.percentile(timings, [50, 95, 99]).tolist()
                )
            )
    return results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "action", choices=("valid", "sealed", "replay", "benchmark", "development")
    )
    action = parser.parse_args().action
    digest = (OUT / "manifest.sha256").read_text().strip()
    decoder = Decoder(PACKAGE, digest)
    if json.loads((PACKAGE / "manifest.json").read_text())["source"] != "20231101.zh":
        raise ValueError("test fixtures cannot be used for evaluation")
    if action == "replay":
        replay()
        return
    if action == "benchmark":
        result = benchmark(decoder)
    elif action == "development":
        dev = OUT.parent / "baseline/dev.json"
        if sha256(dev) != DEV_SHA:
            raise ValueError("unexpected development set")
        result = {
            row["id"]: decoder.decode(row["syllables"], 2)
            for row in json.loads(dev.read_text())
            if row["reported"]
        }
    else:
        if action == "sealed":
            with (OUT / "sealed.lock").open("x") as lock:
                json.dump(
                    dict(
                        manifest=digest,
                        evaluation=sha256(Path(__file__)),
                        data=sha256(DATA / "metadata.json"),
                    ),
                    lock,
                )
        result = evaluate(decoder, action)
    report = json.dumps(
        dict(manifest=digest, results=result), ensure_ascii=False, indent=2
    )
    (OUT / f"{action}.json").write_text(report)
    print(report)


if __name__ == "__main__":
    main()
