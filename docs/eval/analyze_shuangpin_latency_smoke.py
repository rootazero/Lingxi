#!/usr/bin/env python3
"""Smoke checks for ordinary-capture identity validation.

Copies the real historical captures to a temporary directory (never mutating the
evidence), verifies they validate, then injects duplicate and mismatched records and
requires the analyzer to reject each one. No timing claim is made.
"""

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

OP_PREFIX = "INSTDICT_LATENCY_OP "
PROTOCOL_PREFIX = "INSTDICT_LATENCY_PROTOCOL "


def invoke(analyzer: Path, captures: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(analyzer), "--dir", str(captures), "--validate-only"],
        check=False,
        capture_output=True,
        text=True,
    )


def copy_captures(source: Path, target: Path) -> None:
    for index in range(1, 8):
        shutil.copy2(source / f"a{index}.jsonl", target / f"a{index}.jsonl")
    for round_num in range(1, 8):
        for side in ("main", "branch"):
            name = f"round-{round_num}-{side}.jsonl"
            shutil.copy2(source / name, target / name)


def require_failure(result: subprocess.CompletedProcess, needle: str, label: str) -> None:
    combined = result.stdout + result.stderr
    assert result.returncode != 0, combined
    assert needle in combined, f"{label}: missing {needle!r} in {combined}"
    print(f"PASS negative {label}: rejected with {needle!r}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("analyzer", type=Path)
    parser.add_argument("captures", type=Path)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="shuangpin-analyzer-smoke-") as temp:
        captures = Path(temp) / "captures"
        captures.mkdir()
        copy_captures(args.captures, captures)

        baseline = invoke(args.analyzer, captures)
        assert baseline.returncode == 0, baseline.stdout + baseline.stderr
        assert "VALID: 21 ordinary captures" in baseline.stdout, baseline.stdout
        print("PASS historical captures validate without mutation")

        target = captures / "a2.jsonl"
        lines = target.read_text().splitlines()
        duplicate = next(line for line in lines if line.startswith(OP_PREFIX))
        target.write_text("\n".join([*lines, duplicate]) + "\n")
        require_failure(invoke(args.analyzer, captures), "duplicate record", "duplicate")

        copy_captures(args.captures, captures)
        lines = target.read_text().splitlines()
        for index, line in enumerate(lines):
            if line.startswith(OP_PREFIX):
                record = json_line(line)
                record["keys"] = "zzzz"
                lines[index] = OP_PREFIX + json_dumps(record)
                break
        target.write_text("\n".join(lines) + "\n")
        require_failure(invoke(args.analyzer, captures), "keys=", "mismatched keys")

        pathological = captures / "a3.jsonl"
        pathological.write_text(
            pathological.read_text()
            + 'INSTDICT_LATENCY_PATHOLOGICAL_OP {"metric":"l1_first_page_query"}\n'
        )
        require_failure(
            invoke(args.analyzer, captures),
            "pathological records are not valid",
            "pathological separation",
        )


def json_line(line: str) -> dict:
    import json

    return json.loads(line[len(OP_PREFIX) :])


def json_dumps(record: dict) -> str:
    import json

    return json.dumps(record, ensure_ascii=False, separators=(",", ":"))


if __name__ == "__main__":
    main()
