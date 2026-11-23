#!/usr/bin/env python3
"""Focused smoke checks for the installed-dictionary latency probe.

This deliberately uses one sample per operation and no cold-init rounds. It checks
filter/schema behavior only; it is not a latency measurement or a performance gate.
"""

import argparse
import json
import subprocess
from pathlib import Path

OP_PREFIX = "INSTDICT_LATENCY_OP "
DONE_OK = 'INSTDICT_LATENCY_DONE {"status":"ok"}'


def invoke(binary: Path, dict_path: Path, *extra: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [
            str(binary),
            "--dict",
            str(dict_path),
            "--warmup",
            "0",
            "--samples",
            "1",
            "--init-rounds",
            "0",
            *extra,
        ],
        check=False,
        capture_output=True,
        text=True,
    )


def operation_records(output: str) -> list[dict]:
    return [
        json.loads(line[len(OP_PREFIX) :])
        for line in output.splitlines()
        if line.startswith(OP_PREFIX)
    ]


def require_success(result: subprocess.CompletedProcess) -> None:
    assert result.returncode == 0, result.stdout + result.stderr
    assert DONE_OK in result.stdout.splitlines(), result.stdout


def check_metadata(records: list[dict], expected_query_batch: int) -> None:
    for record in records:
        expected_units = (
            "ns_per_sequence"
            if record["op"] == "typing_full"
            else "ns_per_call"
        )
        assert record["units"] == expected_units, record
        expected_batch = (
            expected_query_batch
            if record["op"] == "l1_first_page_query"
            else None
        )
        assert record["query_batch"] == expected_batch, record


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    parser.add_argument("dict", type=Path)
    args = parser.parse_args()

    empty = invoke(
        args.binary,
        args.dict,
        "--scheme",
        "xiaohe",
        "--operation",
        "typing_full",
    )
    assert empty.returncode != 0, empty.stdout + empty.stderr
    assert DONE_OK not in empty.stdout.splitlines(), empty.stdout
    assert not operation_records(empty.stdout), empty.stdout
    print("PASS empty filter: nonzero exit, zero OP records, no DONE ok")

    default = invoke(args.binary, args.dict)
    require_success(default)
    default_records = operation_records(default.stdout)
    assert len(default_records) == 57, len(default_records)
    check_metadata(default_records, expected_query_batch=1)
    print("PASS default matrix: 57 OP records with operation-specific metadata")

    xiaohe = invoke(
        args.binary,
        args.dict,
        "--scheme",
        "xiaohe",
        "--operation",
        "l1_first_page_query",
        "--query-batch",
        "64",
    )
    require_success(xiaohe)
    xiaohe_records = operation_records(xiaohe.stdout)
    assert len(xiaohe_records) == 3, len(xiaohe_records)
    assert {record["word"] for record in xiaohe_records} == {"你好", "飞翔", "组织"}
    assert all(record["scheme"] == "xiaohe" for record in xiaohe_records)
    assert all(record["op"] == "l1_first_page_query" for record in xiaohe_records)
    check_metadata(xiaohe_records, expected_query_batch=64)
    print("PASS Xiaohe batch64: 3 query records, ns_per_call, query_batch=64")


if __name__ == "__main__":
    main()
