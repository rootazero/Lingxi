#!/usr/bin/env python3
"""Focused negative/acceptance tests for analyze_shuangpin_pathological_v2.py.

The tests copy the real 21-capture set into a temporary directory, mutate one
capture at a time, and assert the analyzer's exit code and message.  They also
pin the two intentional freedoms of this matrix: candidate counts may differ
between sides, and display text may differ.

Run:

    python3 docs/eval/test_analyze_shuangpin_pathological_v2.py
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
ANALYZER = REPO / "docs/eval/analyze_shuangpin_pathological_v2.py"
CAPTURES = REPO / ".gstack/baseline/pathological-v2"


def split_line(line: str):
    name, _, body = line.partition(" ")
    return name, json.loads(body) if body.strip() else None


def join_line(name: str, record) -> str:
    return f"{name} {json.dumps(record, ensure_ascii=False)}\n"


def run_analyzer(capture_dir: Path, *extra: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(ANALYZER), "--dir", str(capture_dir), *extra],
        cwd=REPO,
        capture_output=True,
        text=True,
    )


class PathologicalV2AnalyzerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tmp = Path(tempfile.mkdtemp(prefix="pathological-v2-test-"))
        for path in CAPTURES.glob("*.jsonl"):
            shutil.copy2(path, cls.tmp / path.name)
        binaries = CAPTURES / "binaries.sha256"
        if binaries.exists():
            shutil.copy2(binaries, cls.tmp / binaries.name)

    @classmethod
    def tearDownClass(cls) -> None:
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def setUp(self) -> None:
        self.work = Path(tempfile.mkdtemp(prefix="case-", dir=self.tmp))
        for path in self.tmp.glob("*.jsonl"):
            shutil.copy2(path, self.work / path.name)
        binaries = self.tmp / "binaries.sha256"
        if binaries.exists():
            shutil.copy2(binaries, self.work / binaries.name)

    def tearDown(self) -> None:
        shutil.rmtree(self.work, ignore_errors=True)

    def mutate(self, filename: str, predicate, change) -> None:
        path = self.work / filename
        lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
        out = []
        hits = 0
        for line in lines:
            name, record = split_line(line)
            if record is not None and predicate(name, record):
                change(name, record)
                hits += 1
                out.append(join_line(name, record))
            else:
                out.append(line)
        self.assertEqual(hits, 1, f"expected exactly one mutation target in {filename}")
        path.write_text("".join(out), encoding="utf-8")

    # ---- the real data passes ------------------------------------------------

    def test_real_captures_validate(self) -> None:
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("VALID 21 captures", result.stdout)

    # ---- identity / structure rejections ------------------------------------

    def test_duplicate_operation_rejected(self) -> None:
        path = self.work / "aa-a1.jsonl"
        lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
        target = next(line for line in lines if line.startswith("INSTDICT_LATENCY_PATHOLOGICAL_OP "))
        path.write_text("".join(lines) + target, encoding="utf-8")
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("INVALID", result.stderr)

    def test_mismatched_keys_rejected(self) -> None:
        def change(name, record):
            record["keys"] = "zz" + record["keys"][2:]

        self.mutate(
            "aa-a1.jsonl",
            lambda name, r: name == "INSTDICT_LATENCY_PATHOLOGICAL_OP"
            and r["metric"] == "key48_candidate_generation"
            and r["scheme"] == "xiaohe"
            and r["case"] == "valid_repeated_syllables",
            change,
        )
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)

    def test_mismatched_cap_rejected(self) -> None:
        def change(name, record):
            record["cap"] = 47

        self.mutate(
            "aa-a1.jsonl",
            lambda name, r: name == "INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE"
            and r["scheme"] == "xiaohe"
            and r["case"] == "valid_repeated_syllables",
            change,
        )
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)

    def test_mismatched_quantile_rejected(self) -> None:
        def change(name, record):
            record["quantile"] = "t-digest"

        self.mutate(
            "aa-a1.jsonl",
            lambda name, r: name == "INSTDICT_LATENCY_DISPLAY_OP"
            and r["scheme"] == "xiaohe"
            and r["case"] == "short_valid",
            change,
        )
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)

    def test_mismatched_fixture_rejected(self) -> None:
        def change(name, record):
            record["sha256"] = "0" * 64

        self.mutate("aa-a1.jsonl", lambda name, r: name == "INSTDICT_LATENCY_FIXTURE", change)
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)

    def test_malformed_json_rejected(self) -> None:
        path = self.work / "aa-a1.jsonl"
        lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
        lines[5] = "INSTDICT_LATENCY_SCOPE {\n"
        path.write_text("".join(lines), encoding="utf-8")
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)

    def test_missing_capture_rejected(self) -> None:
        (self.work / "aa-a7.jsonl").unlink()
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 2, result.stdout)
        self.assertIn("aa-a7", result.stderr)

    # ---- unresolved is never PASS ------------------------------------------

    def test_zero_denominator_is_blocked_not_pass(self) -> None:
        def change(name, record):
            record["p50_ns"] = 0
            record["p95_ns"] = 0
            record["p99_ns"] = 0
            record["min_ns"] = 0

        self.mutate(
            "aa-a1.jsonl",
            lambda name, r: name == "INSTDICT_LATENCY_PATHOLOGICAL_OP"
            and r["metric"] == "key48_candidate_generation"
            and r["scheme"] == "xiaohe"
            and r["case"] == "valid_repeated_syllables",
            change,
        )
        result = run_analyzer(self.work)
        # The real capture set also contains genuine FAILs, so a zero-denominator
        # identity still exits 1; the point is that the identity itself is
        # reported BLOCKED and never PASS.
        self.assertIn(result.returncode, (1, 2), result.stdout[:2000])
        self.assertNotIn("INVALID", result.stderr)
        line = next(
            line
            for line in result.stdout.splitlines()
            if "key48_candidate_generation" in line
            and "xiaohe" in line
            and "valid_repeated_syllables" in line
            and "BLOCKED" in line
        )
        self.assertNotIn("PASS", line)

    # ---- intentional freedoms ----------------------------------------------

    def test_candidate_count_delta_allowed(self) -> None:
        def acceptance(name, record):
            record["total_candidates"] += 1

        def operation(name, record):
            record["total_candidates"] += 1

        self.mutate(
            "round-1-branch.jsonl",
            lambda name, r: name == "INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE"
            and r["scheme"] == "xiaohe"
            and r["case"] == "repeated_separators",
            acceptance,
        )
        for metric in ("key48_candidate_generation", "l1_first_page_query"):
            self.mutate(
                "round-1-branch.jsonl",
                lambda name, r, metric=metric: name == "INSTDICT_LATENCY_PATHOLOGICAL_OP"
                and r["metric"] == metric
                and r["scheme"] == "xiaohe"
                and r["case"] == "repeated_separators",
                operation,
            )
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_display_text_difference_allowed(self) -> None:
        def change(name, record):
            record["display_sha256"] = "f" * 64
            record["display_len"] += 1

        self.mutate(
            "round-1-branch.jsonl",
            lambda name, r: name == "INSTDICT_LATENCY_DISPLAY_OP"
            and r["scheme"] == "xiaohe"
            and r["case"] == "short_valid",
            change,
        )
        result = run_analyzer(self.work, "--validate-only")
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
