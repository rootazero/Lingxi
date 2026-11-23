#!/usr/bin/env python3
"""Focused smoke checks for the installed-dictionary latency probe.

This deliberately uses one sample per operation and no cold-init rounds. It checks
filter/schema behavior plus the opt-in pathological matrix's acceptance evidence; it
is not a latency measurement or a performance gate.
"""

import argparse
import json
import subprocess
from pathlib import Path

OP_PREFIX = "INSTDICT_LATENCY_OP "
PATHOLOGICAL_ACCEPTANCE_PREFIX = "INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE "
PATHOLOGICAL_OP_PREFIX = "INSTDICT_LATENCY_PATHOLOGICAL_OP "
PATHOLOGICAL_DISPLAY_PREFIX = "INSTDICT_LATENCY_PATHOLOGICAL_DISPLAY "
PATHOLOGICAL_SCOPE_PREFIX = "INSTDICT_LATENCY_PATHOLOGICAL_SCOPE "
DONE_OK = 'INSTDICT_LATENCY_DONE {"status":"ok"}'
PATHOLOGICAL_SCHEMES = [
    "xiaohe",
    "ziranma",
    "microsoft",
    "sogou",
    "abc",
    "jiajia",
    "ziguang",
]
PATHOLOGICAL_CASES = [
    "valid_repeated_syllables",
    "invalid_exact_pair",
    "repeated_separators",
]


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


def prefixed_records(output: str, prefix: str) -> list[dict]:
    return [
        json.loads(line[len(prefix) :])
        for line in output.splitlines()
        if line.startswith(prefix)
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
    assert PATHOLOGICAL_SCOPE_PREFIX not in default.stdout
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

    pathological = invoke(args.binary, args.dict, "--pathological")
    require_success(pathological)
    assert not operation_records(pathological.stdout), "pathological mode leaked ordinary OP"
    assert PATHOLOGICAL_SCOPE_PREFIX in pathological.stdout
    display = prefixed_records(pathological.stdout, PATHOLOGICAL_DISPLAY_PREFIX)
    assert len(display) == 1, display
    assert display[0]["requested_keys"] == 256
    assert display[0]["status"] == "skipped_no_ffi_display_entry"
    assert display[0]["production_candidate_cap"] == 48

    acceptance = prefixed_records(pathological.stdout, PATHOLOGICAL_ACCEPTANCE_PREFIX)
    assert len(acceptance) == 21, len(acceptance)
    identities = {(record["scheme"], record["case"]) for record in acceptance}
    assert identities == {
        (scheme, case)
        for scheme in PATHOLOGICAL_SCHEMES
        for case in PATHOLOGICAL_CASES
    }, identities
    for record in acceptance:
        assert record["cap"] == 48, record
        assert record["accepted_keys"] == 48, record
        assert len(record["keys"]) == 48, record
        assert record["raw_readback"], record
        assert record["rejected_49th"], record
        assert record["enter_readback"], record
        assert record["total_candidates"] > 0, record

    metrics = prefixed_records(pathological.stdout, PATHOLOGICAL_OP_PREFIX)
    assert len(metrics) == 42, len(metrics)
    for record in metrics:
        assert record["cap"] == 48, record
        assert record["accepted_keys"] == 48, record
        assert record["units"] == "ns_per_call", record
        expected_batch = 1 if record["metric"] == "l1_first_page_query" else None
        assert record["query_batch"] == expected_batch, record
        assert record["p50_ns"] <= record["p95_ns"] <= record["p99_ns"], record
    metric_keys = {(record["scheme"], record["case"], record["metric"]) for record in metrics}
    assert metric_keys == {
        (scheme, case, metric)
        for scheme in PATHOLOGICAL_SCHEMES
        for case in PATHOLOGICAL_CASES
        for metric in ("key48_candidate_generation", "l1_first_page_query")
    }, metric_keys
    print("PASS pathological matrix: 21 identities, 48 accepted keys, 42 metric records")


if __name__ == "__main__":
    main()
