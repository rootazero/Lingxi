#!/usr/bin/env python3
"""Reproducible analyzer/gate for the Task17 pathological-v2 captures.

Reads the 21 formal captures produced by the pathological-v2 probe protocol:

    aa-a1 .. aa-a7                (A/A baseline, probe-main)
    round-1-main .. round-7-main  (A/B main side)
    round-1-branch .. round-7-branch (A/B branch side)

It is deliberately standalone: it does NOT import the ignored
`.gstack/baseline/pathological-v2/validate_capture.py` helper and does not read
any ordinary-capture analyzer.

Gate (approved spec section 8 / D3):
  * 42 pathological metric identities are gated: 7 shuangpin schemes x 3 cases
    x {key48_candidate_generation, l1_first_page_query}.
  * 28 display projection identities are gated: 7 schemes x 4 display cases.
  * The 2 `empty_composition` smoke ops are validated but excluded from the gate.
  * Per side, take the median across the 7 rounds of each per-capture
    nearest-rank P50/P95/P99.
  * A/A noise is the median of the six adjacent-pair |new-old|/old P95 noises
    from aa-a1..aa-a7 for the same identity.
  * The P95 gate is max(5%, A/A noise); a relative regression above it FAILs.
  * Absolute branch P95 ceilings: generation <= 5 ms, query <= 20 ms.
    Display has no invented absolute ceiling.
  * Candidate counts may differ between sides. They are reported verbatim as a
    delta and are never used to normalize latency.
  * Display text may change intentionally; its sha256 is reported, not gated.
  * A zero denominator (or unavailable A/A noise) is BLOCKED/unresolved and can
    never become PASS.

Timer quantization is reported as a measurement limitation, not a waiver.

Exit codes: 0 = PASS, 1 = FAIL, 2 = invalid input / unresolved (BLOCKED),
3 = usage error.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import statistics
import subprocess
import sys
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

SCHEMES = ["xiaohe", "ziranma", "microsoft", "sogou", "abc", "jiajia", "ziguang"]
SCHEME_CODES = {name: code for code, name in enumerate(SCHEMES, start=1)}
CASES = ["valid_repeated_syllables", "invalid_exact_pair", "repeated_separators"]
METRICS = ["key48_candidate_generation", "l1_first_page_query"]
DISPLAY_CASES = ["short_valid", "long_valid_256", "invalid_pair", "separators"]
DISPLAY_SCHEME_COUNT = len(SCHEMES)

# Probe constants frozen by provenance.txt / the approved spec.
CAP = 48
WARMUP = 200
SAMPLES = 2000
PAGE_SIZE = 9
QUERY_BATCH = 64
DICT_SHA256 = "3173ba4357952efecde6449453df1988cf63fef472779905c821f1c8f5ed4eef"
DICT_SIZE = 53270120
GENERATION_CEILING_NS = 5_000_000
QUERY_CEILING_NS = 20_000_000

# Derived from the probe's deterministic `invalid_exact_pair` scan (aa, ab, ...)
# and the `encode_keys("ma")` production table. A change here is a probe
# behavior change and must fail identity validation.
VALID_PAIR = "ma"
INVALID_PAIR = {
    "xiaohe": "ab",
    "ziranma": "ab",
    "microsoft": "ab",
    "sogou": "ab",
    "abc": "ar",
    "jiajia": "ab",
    "ziguang": "ab",
}

CAPTURE_NAMES = (
    [f"aa-a{i}" for i in range(1, 8)]
    + [f"round-{i}-main" for i in range(1, 8)]
    + [f"round-{i}-branch" for i in range(1, 8)]
)
AA_NAMES = [f"aa-a{i}" for i in range(1, 8)]
MAIN_NAMES = [f"round-{i}-main" for i in range(1, 8)]
BRANCH_NAMES = [f"round-{i}-branch" for i in range(1, 8)]

RECORD_COUNTS = {
    "INSTDICT_LATENCY_PROTOCOL": 1,
    "INSTDICT_LATENCY_ENV": 1,
    "INSTDICT_LATENCY_SCOPE": 1,
    "INSTDICT_LATENCY_FIXTURE": 1,
    "INSTDICT_LATENCY_INIT": 1,
    "INSTDICT_LATENCY_PATHOLOGICAL_SCOPE": 1,
    "INSTDICT_LATENCY_DISPLAY_SCOPE": 1,
    "INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE": 21,
    "INSTDICT_LATENCY_PATHOLOGICAL_OP": 44,
    "INSTDICT_LATENCY_DISPLAY_OP": 28,
    "INSTDICT_LATENCY_PATHOLOGICAL_ZERO_PROOF": 1,
    "INSTDICT_LATENCY_PATHOLOGICAL_SKIP": 1,
    "INSTDICT_LATENCY_DONE": 1,
}
FORBIDDEN_PREFIXES = {
    "INSTDICT_LATENCY_OP",
    "INSTDICT_LATENCY_ENHANCED_OP",
    "INSTDICT_LATENCY_ERROR",
}
STATIC_RECORDS = [
    "INSTDICT_LATENCY_PROTOCOL",
    "INSTDICT_LATENCY_ENV",
    "INSTDICT_LATENCY_SCOPE",
    "INSTDICT_LATENCY_FIXTURE",
    "INSTDICT_LATENCY_PATHOLOGICAL_SCOPE",
    "INSTDICT_LATENCY_DISPLAY_SCOPE",
    "INSTDICT_LATENCY_PATHOLOGICAL_ZERO_PROOF",
    "INSTDICT_LATENCY_PATHOLOGICAL_SKIP",
    "INSTDICT_LATENCY_DONE",
]


def _is_int(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_hex64(value) -> bool:
    return (
        isinstance(value, str)
        and len(value) == 64
        and all(ch in "0123456789abcdef" for ch in value)
    )


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def expected_keys(scheme: str, case: str) -> str:
    pair = VALID_PAIR if case != "invalid_exact_pair" else INVALID_PAIR[scheme]
    if case == "repeated_separators":
        return pair * 10 + "'" * 8 + pair * 10
    return (pair * ((CAP // len(pair)) + 1))[:CAP]


def display_expected_keys(scheme: str, case: str) -> str:
    if case == "short_valid":
        return VALID_PAIR
    if case == "long_valid_256":
        return (VALID_PAIR * 200)[:256]
    if case == "invalid_pair":
        return INVALID_PAIR[scheme]
    if case == "separators":
        return "'" + VALID_PAIR + "'" + VALID_PAIR + "''" + VALID_PAIR + "'"
    raise KeyError(case)


def matrix_identities() -> List[Tuple[str, str, str]]:
    return [(metric, scheme, case) for scheme in SCHEMES for case in CASES for metric in METRICS]


def display_identities() -> List[Tuple[str, str, str]]:
    return [("display_projection", scheme, case) for scheme in SCHEMES for case in DISPLAY_CASES]


class CaptureError(Exception):
    pass


def parse_capture(path: Path) -> Dict[str, List[dict]]:
    """Parse one capture, rejecting malformed lines and forbidden record types."""
    records: Dict[str, List[dict]] = {name: [] for name in RECORD_COUNTS}
    if not path.exists():
        raise CaptureError(f"{path}: missing capture")
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    if not lines:
        raise CaptureError(f"{path}: empty capture")
    for index, raw in enumerate(lines, start=1):
        if not raw.strip():
            raise CaptureError(f"{path}:{index}: blank line is not allowed")
        if " " not in raw:
            raise CaptureError(f"{path}:{index}: malformed line without a payload: {raw[:80]!r}")
        name, payload = raw.split(" ", 1)
        if name in FORBIDDEN_PREFIXES:
            raise CaptureError(f"{path}:{index}: forbidden record type {name}")
        if name not in RECORD_COUNTS:
            raise CaptureError(f"{path}:{index}: unknown record type {name!r}")
        try:
            record = json.loads(payload)
        except json.JSONDecodeError as exc:
            raise CaptureError(f"{path}:{index}: malformed JSON ({exc}): {payload[:80]!r}") from exc
        if not isinstance(record, dict):
            raise CaptureError(f"{path}:{index}: payload is not a JSON object")
        records[name].append(record)
    return records


def validate_capture(path: Path, records: Dict[str, List[dict]], label: str) -> List[str]:
    errors: List[str] = []
    for name, count in RECORD_COUNTS.items():
        got = len(records[name])
        if got != count:
            errors.append(f"{label}: {name} count {got}, expected {count}")

    def one(name: str) -> Optional[dict]:
        items = records.get(name, [])
        return items[0] if len(items) == 1 else None

    protocol = one("INSTDICT_LATENCY_PROTOCOL")
    fixture = one("INSTDICT_LATENCY_FIXTURE")
    env = one("INSTDICT_LATENCY_ENV")
    pscope = one("INSTDICT_LATENCY_PATHOLOGICAL_SCOPE")
    dscope = one("INSTDICT_LATENCY_DISPLAY_SCOPE")
    zero = one("INSTDICT_LATENCY_PATHOLOGICAL_ZERO_PROOF")
    skip = one("INSTDICT_LATENCY_PATHOLOGICAL_SKIP")
    done = one("INSTDICT_LATENCY_DONE")
    init = one("INSTDICT_LATENCY_INIT")

    if protocol is not None:
        expected = {
            "probe": "installed_dictionary_latency",
            "version": 3,
            "abi_version": 1,
            "host_config_version": 5,
            "quantile": "nearest-rank",
            "units": "operation_specific",
            "page_size": PAGE_SIZE,
            "warmup": WARMUP,
            "samples": SAMPLES,
            "init_rounds": 5,
            "query_batch": QUERY_BATCH,
            "query_batch_applies_to": "l1_first_page_query",
            "mode": "pathological",
            "scheme_filter": None,
            "operation_filter": None,
        }
        for key, value in expected.items():
            if protocol.get(key) != value:
                errors.append(
                    f"{label}: protocol {key}={protocol.get(key)!r}, expected {value!r}"
                )

    if fixture is not None:
        if fixture.get("sha256") != DICT_SHA256:
            errors.append(f"{label}: fixture sha256={fixture.get('sha256')!r}")
        if fixture.get("size_bytes") != DICT_SIZE:
            errors.append(f"{label}: fixture size_bytes={fixture.get('size_bytes')!r}")
        if fixture.get("page_size") != PAGE_SIZE:
            errors.append(f"{label}: fixture page_size={fixture.get('page_size')!r}")
        if fixture.get("jianpin_enabled") != 1:
            errors.append(f"{label}: fixture jianpin_enabled={fixture.get('jianpin_enabled')!r}")
        if fixture.get("scheme_matrix") != ["quanpin"] + SCHEMES:
            errors.append(f"{label}: fixture scheme_matrix={fixture.get('scheme_matrix')!r}")
        if fixture.get("learn_dir") is not None:
            errors.append(f"{label}: fixture learn_dir={fixture.get('learn_dir')!r}")
        if fixture.get("read_only") is not True:
            errors.append(f"{label}: fixture read_only={fixture.get('read_only')!r}")

    if env is not None:
        for key in (
            "os",
            "arch",
            "macos_version",
            "macos_build",
            "hw_model",
            "cpu_brand",
            "logical_cpus",
            "rustc",
            "profile",
        ):
            if key not in env:
                errors.append(f"{label}: ENV missing {key}")
        if env.get("profile") != "release":
            errors.append(f"{label}: ENV profile={env.get('profile')!r}")
        if env.get("debug_assertions") is not False:
            errors.append(f"{label}: ENV debug_assertions={env.get('debug_assertions')!r}")

    if pscope is not None:
        if pscope.get("dict_sha256") != DICT_SHA256:
            errors.append(f"{label}: pathological scope dict sha mismatch")
        if pscope.get("dict_size_bytes") != DICT_SIZE:
            errors.append(f"{label}: pathological scope dict size mismatch")
        if pscope.get("production_candidate_cap") != CAP:
            errors.append(f"{label}: pathological cap={pscope.get('production_candidate_cap')!r}")
        if pscope.get("identity_count") != 21 or pscope.get("cases") != 21:
            errors.append(f"{label}: pathological identity count mismatch")
        expected_schemes: List[str] = []
        expected_cases: List[str] = []
        for scheme in SCHEMES:
            expected_schemes.extend([scheme] * len(CASES))
            expected_cases.extend(CASES)
        if pscope.get("schemes") != expected_schemes:
            errors.append(f"{label}: pathological scope schemes mismatch")
        if pscope.get("case_names") != expected_cases:
            errors.append(f"{label}: pathological scope case_names mismatch")
        if pscope.get("metrics") != METRICS:
            errors.append(f"{label}: pathological scope metrics mismatch")
        if pscope.get("pathological_protocol_version") != 2:
            errors.append(f"{label}: pathological protocol version mismatch")
        if pscope.get("query_batch") != QUERY_BATCH:
            errors.append(f"{label}: pathological scope query_batch mismatch")

    if dscope is not None:
        if dscope.get("display_protocol_version") != 1:
            errors.append(f"{label}: display protocol version mismatch")
        if dscope.get("metrics") != ["display_projection"]:
            errors.append(f"{label}: display scope metrics mismatch")
        if dscope.get("units") != "ns_per_call":
            errors.append(f"{label}: display scope units mismatch")
        if dscope.get("candidate_cap_independent") is not True:
            errors.append(f"{label}: display scope candidate_cap_independent mismatch")
        if dscope.get("page_size_independent") is not True:
            errors.append(f"{label}: display scope page_size_independent mismatch")
        if dscope.get("warmup") != WARMUP:
            errors.append(f"{label}: display scope warmup={dscope.get('warmup')!r}")
        if dscope.get("identity_count") != 28:
            errors.append(f"{label}: display scope identity_count={dscope.get('identity_count')!r}")
        if dscope.get("cases") != DISPLAY_CASES:
            errors.append(f"{label}: display scope cases mismatch")

    if zero is not None:
        if zero.get("total_candidates") != 0 or zero.get("page_candidates") != 0:
            errors.append(f"{label}: zero proof is nonzero: {zero!r}")
        if zero.get("nonempty_zero_candidates_possible") is not False:
            errors.append(f"{label}: zero proof nonempty claim changed")

    if skip is not None:
        if skip.get("case") != "empty_composition" or skip.get("measured") is not True:
            errors.append(f"{label}: unexpected skip record {skip!r}")

    if done is not None and done.get("status") != "ok":
        errors.append(f"{label}: DONE status={done.get('status')!r}")

    if init is not None:
        if init.get("rounds") != 5:
            errors.append(f"{label}: INIT rounds={init.get('rounds')!r}")
        each = init.get("each_ms")
        if (
            not isinstance(each, list)
            or len(each) != 5
            or not all(isinstance(x, (int, float)) and not isinstance(x, bool) and x > 0 for x in each)
        ):
            errors.append(f"{label}: INIT each_ms malformed: {each!r}")

    # --- acceptance records -------------------------------------------------
    acceptance: Dict[Tuple[str, str], dict] = {}
    for record in records["INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE"]:
        scheme = record.get("scheme")
        case = record.get("case")
        identity = (scheme, case)
        where = f"{label}: acceptance {scheme}/{case}"
        if identity in acceptance:
            errors.append(f"{where}: duplicate acceptance identity")
            continue
        acceptance[identity] = record
        if scheme not in SCHEME_CODES:
            errors.append(f"{where}: unknown scheme")
            continue
        if record.get("scheme_code") != SCHEME_CODES[scheme]:
            errors.append(f"{where}: scheme_code={record.get('scheme_code')!r}")
        if case not in CASES:
            errors.append(f"{where}: unknown case")
            continue
        if record.get("cap") != CAP:
            errors.append(f"{where}: cap={record.get('cap')!r}")
        if record.get("accepted_keys") != CAP:
            errors.append(f"{where}: accepted_keys={record.get('accepted_keys')!r}")
        if record.get("keys") != expected_keys(scheme, case):
            errors.append(f"{where}: keys={record.get('keys')!r}, expected probe identity")
        for flag in ("raw_readback", "rejected_49th", "enter_readback"):
            if record.get(flag) is not True:
                errors.append(f"{where}: {flag}={record.get(flag)!r}")
        numeric = [record.get(k) for k in ("total_candidates", "page_candidates", "has_more")]
        if not all(_is_int(v) for v in numeric):
            errors.append(f"{where}: non-integer counts {numeric!r}")
        else:
            total, page, has_more = numeric
            if total < 0 or not 0 <= page <= PAGE_SIZE:
                errors.append(f"{where}: counts total={total} page={page}")
            if total < page:
                errors.append(f"{where}: total_candidates < page_candidates")
            if has_more not in (0, 1):
                errors.append(f"{where}: has_more={has_more}")
    expected_acceptance = {(s, c) for s in SCHEMES for c in CASES}
    if set(acceptance) != expected_acceptance:
        errors.append(
            f"{label}: acceptance identity set mismatch missing="
            f"{sorted(expected_acceptance - set(acceptance))} extra="
            f"{sorted(set(acceptance) - expected_acceptance)}"
        )

    # --- pathological operations -------------------------------------------
    op_seen: Dict[Tuple[str, str, str], dict] = {}
    empty_seen: Dict[str, dict] = {}
    for record in records["INSTDICT_LATENCY_PATHOLOGICAL_OP"]:
        metric = record.get("metric")
        scheme = record.get("scheme")
        case = record.get("case")
        where = f"{label}: op {metric}/{scheme}/{case}"
        if scheme not in SCHEME_CODES:
            errors.append(f"{where}: unknown scheme")
            continue
        if record.get("scheme_code") != SCHEME_CODES[scheme]:
            errors.append(f"{where}: scheme_code={record.get('scheme_code')!r}")
        if metric not in METRICS:
            errors.append(f"{where}: unknown metric")
            continue
        if record.get("warmup") != WARMUP:
            errors.append(f"{where}: warmup={record.get('warmup')!r}")
        if record.get("samples") != SAMPLES:
            errors.append(f"{where}: samples={record.get('samples')!r}")
        if record.get("quantile") != "nearest-rank":
            errors.append(f"{where}: quantile={record.get('quantile')!r}")
        if record.get("units") != "ns_per_call":
            errors.append(f"{where}: units={record.get('units')!r}")
        if record.get("cap") != CAP:
            errors.append(f"{where}: cap={record.get('cap')!r}")
        if metric == "key48_candidate_generation":
            if record.get("query_batch") is not None:
                errors.append(f"{where}: query_batch={record.get('query_batch')!r} on generation")
        elif record.get("query_batch") != QUERY_BATCH:
            errors.append(f"{where}: query_batch={record.get('query_batch')!r}")

        if case == "empty_composition":
            if metric in empty_seen:
                errors.append(f"{where}: duplicate empty_composition metric")
            empty_seen[metric] = record
            if scheme != "xiaohe":
                errors.append(f"{where}: empty composition scheme is not xiaohe")
            if record.get("keys") != "" or record.get("accepted_keys") != 0:
                errors.append(f"{where}: empty composition keys/accepted_keys mismatch")
            if record.get("total_candidates") != 0 or record.get("page_candidates") != 0:
                errors.append(f"{where}: empty composition candidate counts nonzero")
            if record.get("has_more") != 0:
                errors.append(f"{where}: empty composition has_more={record.get('has_more')!r}")
        else:
            identity = (metric, scheme, case)
            if identity in op_seen:
                errors.append(f"{where}: duplicate operation identity")
                continue
            op_seen[identity] = record
            key = (scheme, case)
            if key not in acceptance:
                errors.append(f"{where}: no acceptance identity")
            else:
                if record.get("keys") != acceptance[key].get("keys"):
                    errors.append(f"{where}: keys differ from acceptance")
                if record.get("accepted_keys") != CAP:
                    errors.append(f"{where}: accepted_keys={record.get('accepted_keys')!r}")
                if record.get("total_candidates") != acceptance[key].get("total_candidates"):
                    errors.append(f"{where}: total_candidates differs from acceptance")
            if record.get("page_candidates") != acceptance.get(key, {}).get("page_candidates"):
                errors.append(f"{where}: page_candidates differs from acceptance")
            if record.get("has_more") != acceptance.get(key, {}).get("has_more"):
                errors.append(f"{where}: has_more differs from acceptance")

        numeric = [
            record.get(k)
            for k in (
                "total_candidates",
                "page_candidates",
                "has_more",
                "warmup",
                "samples",
                "p50_ns",
                "p95_ns",
                "p99_ns",
                "min_ns",
                "max_ns",
                "mean_ns",
            )
        ]
        if not all(_is_int(v) for v in numeric):
            errors.append(f"{where}: non-integer numeric field in {numeric!r}")
            continue
        total, page, has_more, _, _, p50, p95, p99, minimum, maximum, mean = numeric
        if not 0 <= page <= PAGE_SIZE:
            errors.append(f"{where}: page_candidates={page}")
        if total < page:
            errors.append(f"{where}: total_candidates={total} < page_candidates={page}")
        if has_more not in (0, 1):
            errors.append(f"{where}: has_more={has_more}")
        if not (0 <= minimum <= p50 <= p95 <= p99 <= maximum):
            errors.append(
                f"{where}: non-monotone quantiles min={minimum} p50={p50} p95={p95} p99={p99} max={maximum}"
            )
        if not minimum <= mean <= maximum:
            errors.append(f"{where}: mean={mean} outside [{minimum}, {maximum}]")

    expected_ops = {(m, s, c) for s in SCHEMES for c in CASES for m in METRICS}
    if set(op_seen) != expected_ops:
        errors.append(
            f"{label}: pathological op identity set mismatch missing="
            f"{sorted(expected_ops - set(op_seen))} extra="
            f"{sorted(set(op_seen) - expected_ops)}"
        )
    if set(empty_seen) != set(METRICS):
        errors.append(f"{label}: empty_composition ops must exist once per metric")

    # --- display operations -------------------------------------------------
    display_seen: Dict[Tuple[str, str], dict] = {}
    for record in records["INSTDICT_LATENCY_DISPLAY_OP"]:
        scheme = record.get("scheme")
        case = record.get("case")
        where = f"{label}: display {scheme}/{case}"
        if scheme not in SCHEME_CODES or case not in DISPLAY_CASES:
            errors.append(f"{where}: unknown scheme/case")
            continue
        key = (scheme, case)
        if key in display_seen:
            errors.append(f"{where}: duplicate display identity")
            continue
        display_seen[key] = record
        if record.get("metric") != "display_projection":
            errors.append(f"{where}: metric={record.get('metric')!r}")
        if record.get("scheme_code") != SCHEME_CODES[scheme]:
            errors.append(f"{where}: scheme_code={record.get('scheme_code')!r}")
        if record.get("warmup") != WARMUP:
            errors.append(f"{where}: warmup={record.get('warmup')!r}")
        if record.get("samples") != SAMPLES:
            errors.append(f"{where}: samples={record.get('samples')!r}")
        if record.get("quantile") != "nearest-rank":
            errors.append(f"{where}: quantile={record.get('quantile')!r}")
        if record.get("units") != "ns_per_call":
            errors.append(f"{where}: units={record.get('units')!r}")
        if record.get("candidate_cap_independent") is not True:
            errors.append(f"{where}: candidate_cap_independent mismatch")
        keys = record.get("keys")
        if keys != display_expected_keys(scheme, case):
            errors.append(f"{where}: display input keys={keys!r}, expected probe identity")
        if record.get("key_count") != len(keys):
            errors.append(f"{where}: key_count={record.get('key_count')!r} != len(keys)")
        if record.get("keys_sha256") != sha256_text(keys):
            errors.append(f"{where}: keys_sha256 mismatch")
        if not _is_int(record.get("display_len")) or record["display_len"] < 0:
            errors.append(f"{where}: display_len={record.get('display_len')!r}")
        if not _is_hex64(record.get("display_sha256")):
            errors.append(f"{where}: display_sha256 is not 64 lowercase hex")
        numeric = [record.get(k) for k in ("p50_ns", "p95_ns", "p99_ns", "min_ns", "max_ns", "mean_ns")]
        if not all(_is_int(v) for v in numeric):
            errors.append(f"{where}: non-integer display numeric {numeric!r}")
            continue
        p50, p95, p99, minimum, maximum, mean = numeric
        if not (0 <= minimum <= p50 <= p95 <= p99 <= maximum):
            errors.append(
                f"{where}: non-monotone quantiles min={minimum} p50={p50} p95={p95} p99={p99} max={maximum}"
            )
        if not minimum <= mean <= maximum:
            errors.append(f"{where}: mean={mean} outside [{minimum}, {maximum}]")

    expected_display = {(s, c) for s in SCHEMES for c in DISPLAY_CASES}
    if set(display_seen) != expected_display:
        errors.append(
            f"{label}: display identity set mismatch missing="
            f"{sorted(expected_display - set(display_seen))} extra="
            f"{sorted(set(display_seen) - expected_display)}"
        )
    return errors


def canonical(record: dict) -> str:
    return json.dumps(record, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def validate_cross_capture(captures: Dict[str, Dict[str, List[dict]]]) -> List[str]:
    errors: List[str] = []
    if set(captures) != set(CAPTURE_NAMES):
        errors.append(
            f"capture set mismatch missing={sorted(set(CAPTURE_NAMES) - set(captures))} "
            f"extra={sorted(set(captures) - set(CAPTURE_NAMES))}"
        )
        return errors
    reference = captures[CAPTURE_NAMES[0]]

    def by_name(records: Dict[str, List[dict]], name: str) -> dict:
        return records[name][0]

    for name in STATIC_RECORDS:
        reference_payload = canonical(by_name(reference, name))
        for capture_name in CAPTURE_NAMES[1:]:
            payload = canonical(by_name(captures[capture_name], name))
            if payload != reference_payload:
                errors.append(f"{capture_name}: {name} payload differs from {CAPTURE_NAMES[0]}")

    reference_init = dict(by_name(reference, "INSTDICT_LATENCY_INIT"))
    reference_init.pop("each_ms", None)
    for capture_name in CAPTURE_NAMES[1:]:
        init = dict(by_name(captures[capture_name], "INSTDICT_LATENCY_INIT"))
        init.pop("each_ms", None)
        if canonical(init) != canonical(reference_init):
            errors.append(f"{capture_name}: INIT payload differs (excluding each_ms)")

    # Acceptance structural equality; total_candidates is allowed to differ.
    acceptance_fields = (
        "scheme_code",
        "detail",
        "keys",
        "cap",
        "accepted_keys",
        "raw_readback",
        "rejected_49th",
        "enter_readback",
        "page_candidates",
        "has_more",
    )
    for name in CAPTURE_NAMES[1:]:
        reference_map = {
            (r.get("scheme"), r.get("case")): r
            for r in captures[CAPTURE_NAMES[0]]["INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE"]
        }
        current_map = {
            (r.get("scheme"), r.get("case")): r
            for r in captures[name]["INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE"]
        }
        if set(current_map) != set(reference_map):
            errors.append(f"{name}: acceptance identity set differs")
            continue
        for identity, record in current_map.items():
            for field in acceptance_fields:
                if record.get(field) != reference_map[identity].get(field):
                    errors.append(
                        f"{name}: acceptance {identity} {field} differs from {CAPTURE_NAMES[0]}"
                    )

    # Operation settings/keys must be identical; candidate counts may differ.
    op_fields = ("keys", "cap", "accepted_keys", "warmup", "samples", "quantile", "units", "query_batch")
    reference_ops = {
        (r["metric"], r["scheme"], r["case"]): r
        for r in reference["INSTDICT_LATENCY_PATHOLOGICAL_OP"]
    }
    for name in CAPTURE_NAMES[1:]:
        current_ops = {
            (r["metric"], r["scheme"], r["case"]): r
            for r in captures[name]["INSTDICT_LATENCY_PATHOLOGICAL_OP"]
        }
        if set(current_ops) != set(reference_ops):
            errors.append(f"{name}: operation identity set differs")
            continue
        for identity, record in current_ops.items():
            for field in op_fields:
                if record.get(field) != reference_ops[identity].get(field):
                    errors.append(f"{name}: op {identity} {field} differs from {CAPTURE_NAMES[0]}")

    # Display input identities are fixed; display text may change intentionally.
    display_fields = ("keys", "key_count", "keys_sha256", "warmup", "samples", "quantile", "units", "candidate_cap_independent")
    reference_display = {
        (r["scheme"], r["case"]): r for r in reference["INSTDICT_LATENCY_DISPLAY_OP"]
    }
    for name in CAPTURE_NAMES[1:]:
        current_display = {
            (r["scheme"], r["case"]): r for r in captures[name]["INSTDICT_LATENCY_DISPLAY_OP"]
        }
        if set(current_display) != set(reference_display):
            errors.append(f"{name}: display identity set differs")
            continue
        for identity, record in current_display.items():
            for field in display_fields:
                if record.get(field) != reference_display[identity].get(field):
                    errors.append(f"{name}: display {identity} {field} differs from {CAPTURE_NAMES[0]}")
    return errors


def index_ops(records: Dict[str, List[dict]]) -> Dict[Tuple[str, str, str], dict]:
    return {
        (r["metric"], r["scheme"], r["case"]): r for r in records["INSTDICT_LATENCY_PATHOLOGICAL_OP"]
    }


def index_display(records: Dict[str, List[dict]]) -> Dict[Tuple[str, str], dict]:
    return {(r["scheme"], r["case"]): r for r in records["INSTDICT_LATENCY_DISPLAY_OP"]}


def median(values: Iterable[float]) -> float:
    """Project-specified median (mean of the two central ranks for even length)."""
    return float(statistics.median(list(values)))


def identity_percentiles(
    captures: Dict[str, Dict[str, List[dict]]],
    names: List[str],
    identity: Tuple[str, str, str],
    display: bool,
) -> Tuple[float, float, float]:
    p50s, p95s, p99s = [], [], []
    for name in names:
        if display:
            record = index_display(captures[name])[(identity[1], identity[2])]
        else:
            record = index_ops(captures[name])[identity]
        p50s.append(record["p50_ns"])
        p95s.append(record["p95_ns"])
        p99s.append(record["p99_ns"])
    return median(p50s), median(p95s), median(p99s)


def aa_noise(
    captures: Dict[str, Dict[str, List[dict]]],
    identity: Tuple[str, str, str],
    display: bool,
) -> Tuple[Optional[float], Optional[str]]:
    p95s: List[int] = []
    for name in AA_NAMES:
        if display:
            record = index_display(captures[name])[(identity[1], identity[2])]
        else:
            record = index_ops(captures[name])[identity]
        p95s.append(record["p95_ns"])
    noises: List[float] = []
    for first, second in zip(p95s, p95s[1:]):
        if first == 0:
            return None, f"A/A P95 denominator is zero in {identity}"
        noises.append(abs(second - first) / first * 100.0)
    return median(noises), None


def evaluate(
    captures: Dict[str, Dict[str, List[dict]]],
) -> Tuple[List[dict], List[dict], List[dict]]:
    """Return (pathological rows, display rows, empty-composition diagnostics)."""
    pathological_rows: List[dict] = []
    for identity in matrix_identities():
        metric, scheme, case = identity
        p50_m, p95_m, p99_m = identity_percentiles(captures, MAIN_NAMES, identity, False)
        p50_b, p95_b, p99_b = identity_percentiles(captures, BRANCH_NAMES, identity, False)
        noise, noise_error = aa_noise(captures, identity, False)
        row = {
            "metric": metric,
            "scheme": scheme,
            "case": case,
            "main": (p50_m, p95_m, p99_m),
            "branch": (p50_b, p95_b, p99_b),
            "noise": noise,
            "noise_error": noise_error,
            "ceiling": GENERATION_CEILING_NS if metric == "key48_candidate_generation" else QUERY_CEILING_NS,
        }
        row.update(verdict_for(row))
        pathological_rows.append(row)

    display_rows: List[dict] = []
    for identity in display_identities():
        _, scheme, case = identity
        p50_m, p95_m, p99_m = identity_percentiles(captures, MAIN_NAMES, identity, True)
        p50_b, p95_b, p99_b = identity_percentiles(captures, BRANCH_NAMES, identity, True)
        noise, noise_error = aa_noise(captures, identity, True)
        row = {
            "metric": "display_projection",
            "scheme": scheme,
            "case": case,
            "main": (p50_m, p95_m, p99_m),
            "branch": (p50_b, p95_b, p99_b),
            "noise": noise,
            "noise_error": noise_error,
            "ceiling": None,
        }
        row.update(verdict_for(row))
        display_rows.append(row)

    empty_rows: List[dict] = []
    for metric in METRICS:
        identity = (metric, "xiaohe", "empty_composition")
        p50_m, p95_m, p99_m = identity_percentiles(captures, MAIN_NAMES, identity, False)
        p50_b, p95_b, p99_b = identity_percentiles(captures, BRANCH_NAMES, identity, False)
        noise, noise_error = aa_noise(captures, identity, False)
        row = {
            "metric": metric,
            "scheme": "xiaohe",
            "case": "empty_composition",
            "main": (p50_m, p95_m, p99_m),
            "branch": (p50_b, p95_b, p99_b),
            "noise": noise,
            "noise_error": noise_error,
            "ceiling": None,
        }
        row.update(verdict_for(row))
        row["verdict"] = "NOT-GATED"
        empty_rows.append(row)
    return pathological_rows, display_rows, empty_rows


def verdict_for(row: dict) -> dict:
    main_p95 = row["main"][1]
    branch_p95 = row["branch"][1]
    if main_p95 == 0:
        return {"regression": None, "gate": None, "verdict": "BLOCKED", "reason": "main P95 denominator is zero"}
    if row["noise"] is None:
        return {"regression": None, "gate": None, "verdict": "BLOCKED", "reason": row["noise_error"]}
    regression = (branch_p95 - main_p95) / main_p95 * 100.0
    gate = max(5.0, row["noise"])
    relative_fail = regression > gate
    absolute_fail = row["ceiling"] is not None and branch_p95 > row["ceiling"]
    if relative_fail or absolute_fail:
        reasons = []
        if relative_fail:
            reasons.append(f"relative P95 regression {regression:+.2f}% > gate {gate:.2f}%")
        if absolute_fail:
            reasons.append(f"absolute branch P95 {branch_p95} ns > {row['ceiling']} ns")
        return {"regression": regression, "gate": gate, "verdict": "FAIL", "reason": "; ".join(reasons)}
    return {"regression": regression, "gate": gate, "verdict": "PASS", "reason": ""}


def candidate_count_rows(captures: Dict[str, Dict[str, List[dict]]]) -> List[dict]:
    rows: List[dict] = []
    for scheme in SCHEMES:
        for case in CASES:
            main_counts = sorted(
                {
                    index_acceptance(captures[name])[(scheme, case)]["total_candidates"]
                    for name in MAIN_NAMES
                }
            )
            branch_counts = sorted(
                {
                    index_acceptance(captures[name])[(scheme, case)]["total_candidates"]
                    for name in BRANCH_NAMES
                }
            )
            aa_counts = sorted(
                {
                    index_acceptance(captures[name])[(scheme, case)]["total_candidates"]
                    for name in AA_NAMES
                }
            )
            if len(main_counts) == 1 and len(branch_counts) == 1:
                delta = "%+d" % (branch_counts[0] - main_counts[0])
            else:
                delta = "varies"
            rows.append(
                {
                    "scheme": scheme,
                    "case": case,
                    "aa": aa_counts,
                    "main": main_counts,
                    "branch": branch_counts,
                    "delta": delta,
                }
            )
    return rows


def index_acceptance(records: Dict[str, List[dict]]) -> Dict[Tuple[str, str], dict]:
    return {(r["scheme"], r["case"]): r for r in records["INSTDICT_LATENCY_PATHOLOGICAL_ACCEPTANCE"]}


def display_text_rows(captures: Dict[str, Dict[str, List[dict]]]) -> List[dict]:
    rows: List[dict] = []
    for scheme in SCHEMES:
        for case in DISPLAY_CASES:
            main_hashes = sorted(
                {index_display(captures[name])[(scheme, case)]["display_sha256"] for name in MAIN_NAMES}
            )
            branch_hashes = sorted(
                {index_display(captures[name])[(scheme, case)]["display_sha256"] for name in BRANCH_NAMES}
            )
            aa_hashes = sorted(
                {index_display(captures[name])[(scheme, case)]["display_sha256"] for name in AA_NAMES}
            )
            rows.append(
                {
                    "scheme": scheme,
                    "case": case,
                    "aa_stable": len(aa_hashes) == 1,
                    "main_stable": len(main_hashes) == 1,
                    "branch_stable": len(branch_hashes) == 1,
                    "main_vs_branch": "same" if main_hashes == branch_hashes else "differs",
                }
            )
    return rows


def fmt_percentiles(value: Tuple[float, float, float]) -> Tuple[str, str, str]:
    return tuple(f"{v:.0f}" for v in value)  # type: ignore[return-value]


def source_identity() -> Tuple[str, str]:
    """Return (HEAD commit, dirty-file summary) for the repository holding this script."""
    repo = Path(__file__).resolve().parents[2]
    try:
        head = subprocess.run(
            ["git", "rev-parse", "HEAD"], cwd=repo, capture_output=True, text=True, check=True
        ).stdout.strip()
        status = subprocess.run(
            ["git", "status", "--porcelain"], cwd=repo, capture_output=True, text=True, check=True
        ).stdout.strip()
        return head or "unknown", status
    except (OSError, subprocess.SubprocessError):
        return "unknown", ""


def render_markdown(
    captures: Dict[str, Dict[str, List[dict]]],
    pathological_rows: List[dict],
    display_rows: List[dict],
    empty_rows: List[dict],
    candidate_rows: List[dict],
    text_rows: List[dict],
    binaries_sha: str,
    source_head: str,
    source_status: str,
) -> str:
    lines: List[str] = []
    gated = pathological_rows + display_rows
    fails = [r for r in gated if r["verdict"] == "FAIL"]
    unresolved = [r for r in gated if r["verdict"] == "BLOCKED"]
    passes = [r for r in gated if r["verdict"] == "PASS"]
    if fails:
        overall = "BLOCKED"
        overall_detail = f"{len(fails)} FAIL, {len(unresolved)} unresolved"
    elif unresolved:
        overall = "BLOCKED"
        overall_detail = f"0 FAIL, {len(unresolved)} unresolved"
    else:
        overall = "PASS"
        overall_detail = f"{len(passes)} PASS, 0 FAIL, 0 unresolved"

    env = captures[CAPTURE_NAMES[0]]["INSTDICT_LATENCY_ENV"][0]
    fixture = captures[CAPTURE_NAMES[0]]["INSTDICT_LATENCY_FIXTURE"][0]
    protocol = captures[CAPTURE_NAMES[0]]["INSTDICT_LATENCY_PROTOCOL"][0]
    pscope = captures[CAPTURE_NAMES[0]]["INSTDICT_LATENCY_PATHOLOGICAL_SCOPE"][0]
    dscope = captures[CAPTURE_NAMES[0]]["INSTDICT_LATENCY_DISPLAY_SCOPE"][0]

    lines.append("# Task 17 pathological-v2 gate analysis (A/A + 7 A/B rounds)")
    lines.append("")
    lines.append(f"**Overall verdict: {overall}** — {overall_detail}.")
    lines.append("")
    lines.append("Reproduce with:")
    lines.append("")
    lines.append("```bash")
    lines.append("python3 docs/eval/analyze_shuangpin_pathological_v2.py \\")
    lines.append("  --dir .gstack/baseline/pathological-v2 \\")
    lines.append("  --markdown docs/eval/2026-11-23-task17-pathological-v2-analysis.md")
    lines.append("```")
    lines.append("")
    lines.append("## Input identity and environment")
    lines.append("")
    lines.append(f"- Source commit: `{source_head}`.")
    if source_status:
        dirty = "\n".join(f"  {line}" for line in source_status.splitlines())
        lines.append(
            "- Working tree at analysis time was not clean (the analyzer, its result and reports are the "
            "scoped changes):"
        )
        lines.append("")
        lines.append("```")
        lines.append(dirty)
        lines.append("```")
    else:
        lines.append("- Working tree at analysis time matched the source commit.")
    lines.append(f"- Captures: {len(CAPTURE_NAMES)} = 7 A/A (`aa-a1`..`aa-a7`, probe-main) + 7 A/B rounds (`round-N-main`, `round-N-branch`).")
    lines.append(
        "- Capture SHA256 manifest: `docs/eval/2026-11-23-task17-pathological-v2-capture-sha256.txt` "
        "(21 entries, one per capture)."
    )
    lines.append(
        f"- Dictionary: `{fixture['dict_path']}` size {fixture['size_bytes']} bytes, sha256 `{fixture['sha256']}`."
    )
    lines.append(
        f"- Machine: {env['hw_model']} / {env['cpu_brand']} / {env['logical_cpus']} logical CPUs; "
        f"macOS {env['macos_version']} ({env['macos_build']}); {env['rustc']}; profile {env['profile']}, "
        f"debug_assertions {env['debug_assertions']}."
    )
    lines.append(
        f"- Probe protocol: version {protocol['version']}, abi {protocol['abi_version']}, mode `{protocol['mode']}`, "
        f"quantile `{protocol['quantile']}`, warmup {protocol['warmup']}, samples {protocol['samples']}, "
        f"init rounds {protocol['init_rounds']}, page size {protocol['page_size']}, query batch {protocol['query_batch']}."
    )
    lines.append(
        f"- Pathological scope: production candidate cap {pscope['production_candidate_cap']}, "
        f"21 acceptance identities, metrics {pscope['metrics']}."
    )
    lines.append(
        f"- Display scope: projection only, {dscope['identity_count']} identities, "
        f"4 cases x 7 schemes, cap/page independent."
    )
    if binaries_sha:
        lines.append("- Probe binary identities (`binaries.sha256`):")
        lines.append("")
        lines.append("```")
        lines.append(binaries_sha.rstrip())
        lines.append("```")
    lines.append("")
    lines.append("## Validation")
    lines.append("")
    lines.append(
        "All 21 captures passed strict parsing and identity checks: exact record counts, "
        "21 accepted 48-key identities with raw readback / rejected 49th key / raw Enter readback, "
        "42 gated pathological operations plus 2 `empty_composition` smoke operations, "
        "28 display operations, exact scheme codes, keys, cap 48, warmup 200, samples 2000, "
        "nearest-rank quantiles, monotone quantiles, page/has_more bounds, zero proof, skip and DONE records. "
        "Static payloads are byte-identical across all 21 captures (INIT compared without its informational `each_ms`). "
        "Duplicate, missing, malformed, ordinary-record and cross-capture setting mismatches are rejected."
    )
    lines.append("")
    lines.append("## Gate result summary")
    lines.append("")
    lines.append(f"- Gated identities: **{len(gated)}** ({len(pathological_rows)} pathological metric + {len(display_rows)} display).")
    lines.append(f"- PASS: **{len(passes)}**")
    lines.append(f"- FAIL: **{len(fails)}**")
    lines.append(f"- BLOCKED/unresolved: **{len(unresolved)}**")
    if fails:
        worst = max(fails, key=lambda r: r["regression"] if r["regression"] is not None else -1e9)
        lines.append(
            f"- Worst failing relative P95 regression: `{worst['metric']}/{worst['scheme']}/{worst['case']}` "
            f"{worst['regression']:+.2f}% (gate {worst['gate']:.2f}%)."
        )
    if passes:
        worst_pass = max(passes, key=lambda r: r["regression"] if r["regression"] is not None else -1e9)
        lines.append(
            f"- Largest passing relative P95 regression: `{worst_pass['metric']}/{worst_pass['scheme']}/{worst_pass['case']}` "
            f"{worst_pass['regression']:+.2f}% (gate {worst_pass['gate']:.2f}%)."
        )
    lines.append("")
    lines.append("### Failures and unresolved identities")
    lines.append("")
    if not fails and not unresolved:
        lines.append("No failures and no unresolved identities.")
    else:
        lines.append("| metric | scheme | case | main P95 ns | branch P95 ns | reg% | A/A noise% | gate% | verdict | reason |")
        lines.append("|---|---|---|---:|---:|---:|---:|---:|---|---|")
        for row in fails + unresolved:
            reg = "n/a" if row["regression"] is None else f"{row['regression']:+.2f}"
            noise = "n/a" if row["noise"] is None else f"{row['noise']:.2f}"
            gate = "n/a" if row["gate"] is None else f"{row['gate']:.2f}"
            lines.append(
                f"| {row['metric']} | {row['scheme']} | {row['case']} | {row['main'][1]:.0f} | "
                f"{row['branch'][1]:.0f} | {reg} | {noise} | {gate} | {row['verdict']} | {row['reason']} |"
            )
    lines.append("")
    lines.append("## Pathological metrics: 42 gated identities")
    lines.append("")
    lines.append(
        "Values are per-side medians across the 7 rounds of per-capture nearest-rank percentiles. "
        "`reg%` compares branch P95 to main P95. `A/A%` is the median of six adjacent A/A P95 noises. "
        "`gate%` is `max(5%, A/A%)`. Absolute ceilings are applied to branch P95 "
        "(generation 5 ms, query 20 ms)."
    )
    lines.append("")
    lines.append("| metric | scheme | case | P50 main | P95 main | P99 main | P50 branch | P95 branch | P99 branch | reg% | A/A% | gate% | verdict |")
    lines.append("|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    for row in pathological_rows:
        m = fmt_percentiles(row["main"])
        b = fmt_percentiles(row["branch"])
        reg = "n/a" if row["regression"] is None else f"{row['regression']:+.2f}"
        noise = "n/a" if row["noise"] is None else f"{row['noise']:.2f}"
        gate = "n/a" if row["gate"] is None else f"{row['gate']:.2f}"
        lines.append(
            f"| {row['metric']} | {row['scheme']} | {row['case']} | {m[0]} | {m[1]} | {m[2]} | "
            f"{b[0]} | {b[1]} | {b[2]} | {reg} | {noise} | {gate} | {row['verdict']} |"
        )
    lines.append("")
    lines.append("## Display projection: 28 gated identities")
    lines.append("")
    lines.append("No absolute display ceiling is asserted. Timer quantization is a known limitation (see below).")
    lines.append("")
    lines.append("| scheme | case | P50 main | P95 main | P99 main | P50 branch | P95 branch | P99 branch | reg% | A/A% | gate% | verdict |")
    lines.append("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    for row in display_rows:
        m = fmt_percentiles(row["main"])
        b = fmt_percentiles(row["branch"])
        reg = "n/a" if row["regression"] is None else f"{row['regression']:+.2f}"
        noise = "n/a" if row["noise"] is None else f"{row['noise']:.2f}"
        gate = "n/a" if row["gate"] is None else f"{row['gate']:.2f}"
        lines.append(
            f"| {row['scheme']} | {row['case']} | {m[0]} | {m[1]} | {m[2]} | {b[0]} | {b[1]} | {b[2]} | "
            f"{reg} | {noise} | {gate} | {row['verdict']} |"
        )
    lines.append("")
    lines.append("## Excluded smoke identity: empty composition")
    lines.append("")
    lines.append("Validated but **not gated** (zero candidates by construction).")
    lines.append("")
    lines.append("| metric | P50 main | P95 main | P99 main | P50 branch | P95 branch | P99 branch |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|")
    for row in empty_rows:
        m = fmt_percentiles(row["main"])
        b = fmt_percentiles(row["branch"])
        lines.append(f"| {row['metric']} | {m[0]} | {m[1]} | {m[2]} | {b[0]} | {b[1]} | {b[2]} |")
    lines.append("")
    lines.append("## Candidate-count delta (reported, never normalized)")
    lines.append("")
    lines.append(
        "Candidate counts may legitimately differ between sides. Latency values above are used exactly as captured; "
        "no per-candidate or other normalization is applied. Acceptance `total_candidates` per identity:"
    )
    lines.append("")
    lines.append("| scheme | case | A/A | main | branch | delta |")
    lines.append("|---|---|---|---:|---:|---:|")
    for row in candidate_rows:
        aa = ",".join(str(x) for x in row["aa"])
        main = ",".join(str(x) for x in row["main"])
        branch = ",".join(str(x) for x in row["branch"])
        lines.append(f"| {row['scheme']} | {row['case']} | {aa} | {main} | {branch} | {row['delta']} |")
    lines.append("")
    lines.append("## Display text identity")
    lines.append("")
    lines.append(
        "Display text may change intentionally. Only input identity and percentiles are gated; "
        "`display_sha256` differences are reported here."
    )
    lines.append("")
    differing = [row for row in text_rows if row["main_vs_branch"] != "same"]
    unstable = [row for row in text_rows if not (row["aa_stable"] and row["main_stable"] and row["branch_stable"])]
    lines.append(f"- main vs branch text differs on **{len(differing)}** of {len(text_rows)} display identities.")
    if differing:
        for row in differing:
            lines.append(f"  - `{row['scheme']}/{row['case']}`")
    lines.append(f"- Unstable text within any side/capture set: **{len(unstable)}** identities.")
    if unstable:
        for row in unstable:
            lines.append(
                f"  - `{row['scheme']}/{row['case']}` (aa stable={row['aa_stable']}, "
                f"main stable={row['main_stable']}, branch stable={row['branch_stable']})"
            )
    lines.append("")
    lines.append("## Limits of this evidence")
    lines.append("")
    lines.append(
        "1. **Timer quantization (limitation, not waiver).** Sub-500 ns display/query percentiles land on "
        "the Mach absolute-time tick (~41.67 ns on this machine). Observed sub-150 ns P50 values take only "
        "integer or half-integer multiples of that tick, so small percentage changes may be one-tick artifacts. "
        "They are still gated exactly as specified; this limitation explains noise, it does not excuse a regression."
    )
    lines.append(
        "2. **Display metadata field.** `DISPLAY_SCOPE.samples` is 7 (the probe writes `cases.len()/4`, i.e. the "
        "scheme count), while every `DISPLAY_OP` records `samples=2000`. The gate uses the per-operation value 2000 "
        "and treats the scope field as a mislabeled metadata quirk, not as evidence of 7 samples."
    )
    lines.append(
        "3. **Scope.** Only Rust FFI candidate generation/query and the pure `display_pinyin` projection are measured. "
        "AppKit/Swift delivery, panel rendering, IME process launch, cloud, local AI, and end-to-end visible latency "
        "are out of scope; L2 is not measured because this probe deliberately does not enable the AI proposal path."
    )
    lines.append(
        "4. **Interleaving.** A/A pairs and A/B rounds were captured sequentially on one machine with the frozen "
        "probe flags; no builds or other CPU-heavy work ran alongside. This is a valid relative comparison, not a "
        "guarantee that other machines or later system states reproduce the absolute numbers."
    )
    return "\n".join(lines) + "\n"


def print_table(rows: List[dict], title: str) -> None:
    print(title)
    header = (
        f"{'metric':<28s} {'scheme':<10s} {'case':<24s} "
        f"{'P50m':>10s} {'P50b':>10s} {'P95m':>10s} {'P95b':>10s} {'P99m':>10s} {'P99b':>10s} "
        f"{'reg%':>8s} {'AA%':>8s} {'gate%':>8s} verdict"
    )
    print(header)
    print("-" * len(header))
    for row in rows:
        m = row["main"]
        b = row["branch"]
        reg = "n/a" if row["regression"] is None else f"{row['regression']:+.2f}"
        noise = "n/a" if row["noise"] is None else f"{row['noise']:.2f}"
        gate = "n/a" if row["gate"] is None else f"{row['gate']:.2f}"
        print(
            f"{row['metric']:<28s} {row['scheme']:<10s} {row['case']:<24s} "
            f"{m[0]:>10.0f} {b[0]:>10.0f} {m[1]:>10.0f} {b[1]:>10.0f} {m[2]:>10.0f} {b[2]:>10.0f} "
            f"{reg:>8s} {noise:>8s} {gate:>8s} {row['verdict']}"
        )
    print()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dir", type=Path, default=Path(".gstack/baseline/pathological-v2"))
    parser.add_argument("--validate-only", action="store_true", help="validate identities and exit")
    parser.add_argument("--markdown", type=Path, default=None, help="write a markdown report")
    parser.add_argument("--json", type=Path, default=None, help="write machine-readable rows")
    args = parser.parse_args()

    captures: Dict[str, Dict[str, List[dict]]] = {}
    errors: List[str] = []
    for name in CAPTURE_NAMES:
        path = args.dir / f"{name}.jsonl"
        try:
            records = parse_capture(path)
        except CaptureError as exc:
            errors.append(str(exc))
            continue
        errors.extend(validate_capture(path, records, name))
        captures[name] = records

    if not errors:
        errors.extend(validate_cross_capture(captures))

    if errors:
        print("INVALID", file=sys.stderr)
        for error in errors:
            print(f"- {error}", file=sys.stderr)
        return 2

    if args.validate_only:
        print(
            f"VALID {len(captures)} captures; 21 acceptance identities, "
            f"42 gated pathological metrics + 2 empty-composition smoke ops, "
            f"28 display metrics; warmup={WARMUP}, samples={SAMPLES}, cap={CAP}, "
            f"page_size={PAGE_SIZE}, query_batch={QUERY_BATCH}, dict={DICT_SHA256[:12]}"
        )
        return 0

    pathological_rows, display_rows, empty_rows = evaluate(captures)
    candidate_rows = candidate_count_rows(captures)
    text_rows = display_text_rows(captures)
    source_head, source_status = source_identity()
    binaries_path = args.dir / "binaries.sha256"
    binaries_sha = binaries_path.read_text(encoding="utf-8") if binaries_path.exists() else ""

    print_table(pathological_rows, "PATHOLOGICAL METRICS (42 gated identities)")
    print_table(display_rows, "DISPLAY PROJECTION (28 gated identities)")
    print_table(empty_rows, "EMPTY COMPOSITION (validated, not gated)")

    gated = pathological_rows + display_rows
    fails = [r for r in gated if r["verdict"] == "FAIL"]
    unresolved = [r for r in gated if r["verdict"] == "BLOCKED"]
    passes = [r for r in gated if r["verdict"] == "PASS"]
    print("SUMMARY")
    print(f"  gated={len(gated)} pass={len(passes)} fail={len(fails)} blocked={len(unresolved)}")
    if fails:
        worst = max(fails, key=lambda r: r["regression"] if r["regression"] is not None else -1e9)
        print(
            f"  worst FAIL: {worst['metric']}/{worst['scheme']}/{worst['case']} "
            f"reg={worst['regression']:+.2f}% gate={worst['gate']:.2f}% main_p95={worst['main'][1]:.0f} "
            f"branch_p95={worst['branch'][1]:.0f}"
        )
    for row in fails + unresolved:
        print(f"  {row['verdict']}: {row['metric']}/{row['scheme']}/{row['case']} — {row['reason']}")

    if args.markdown is not None:
        args.markdown.write_text(
            render_markdown(
                captures,
                pathological_rows,
                display_rows,
                empty_rows,
                candidate_rows,
                text_rows,
                binaries_sha,
                source_head,
                source_status,
            ),
            encoding="utf-8",
        )
        print(f"wrote {args.markdown}")

    if args.json is not None:
        payload = {
            "gated": gated,
            "empty_composition": empty_rows,
            "candidate_counts": candidate_rows,
            "display_text": text_rows,
        }
        args.json.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    if fails or unresolved:
        return 1 if fails else 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
