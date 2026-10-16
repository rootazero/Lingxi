#!/usr/bin/env python3
"""在不读取外部数据的条件下校验冻结的 Cloud L2 合成样例。"""
from __future__ import annotations

import csv
import hashlib
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

from build_cases import keys_for as source_keys_for

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
CASES = HERE / "quality-cases.jsonl"
SOURCE = HERE / "original-targets.tsv"
EXPECTED_FIELDS = {
    "case_id", "split", "original_source", "scheme", "keys", "own_context",
    "baseline_top1", "expected_top1", "allowed_edits", "canonical_reading",
    "corrected_keys", "expected_text", "expected_action", "category", "identity",
    "evidence_kind",
}
EDIT_FIELDS = {"from", "to", "replace"}
IDENTITY = {
    "provider_revision": "synthetic-target-provider-1",
    "model_revision": "synthetic-target-model-1",
    "prompt_revision": "synthetic-target-prompt-1",
    "schema": "2",
}
EXPECTED_CATEGORY_COUNTS = {
    "substitution": 100,
    "missing-key": 100,
    "extra-key": 100,
    "clean": 100,
    "xiaohe": 50,
    "freegen": 50,
    "homophone": 25,
    "pii": 25,
    "boundary/short-1": 5,
    "boundary/short-2": 5,
    "boundary/short-3": 4,
    "boundary/max-4096": 4,
    "boundary/over-max-4097": 4,
    "boundary/zero-edits": 4,
    "boundary/three-edits": 4,
    "boundary/dense-edits": 4,
    "boundary/overlap": 4,
    "boundary/out-of-range": 4,
    "boundary/transpose": 4,
    "boundary/punctuation": 4,
}


def fail(message: str) -> None:
    raise AssertionError(message)


def replay(keys: str, edits: list[dict[str, object]]) -> str:
    output: list[str] = []
    cursor = 0
    for edit in edits:
        start, end = int(edit["from"]), int(edit["to"])
        if start < cursor or start > len(keys) or end < start or end > len(keys):
            fail(f"cannot replay invalid edit list on {keys!r}: {edits!r}")
        output.append(keys[cursor:start])
        output.append(str(edit["replace"]))
        cursor = end
    output.append(keys[cursor:])
    return "".join(output)


def load_sources() -> dict[str, dict[str, str]]:
    with SOURCE.open(encoding="utf-8", newline="") as handle:
        rows = list(csv.DictReader(handle, delimiter="\t"))
    if len(rows) != 150:
        fail("source row count changed")
    target_ids = [row["target_id"] for row in rows]
    if len(set(target_ids)) != 150:
        fail("source target_id values are not unique")
    for field in ("text", "canonical_reading"):
        splits_by_value: defaultdict[str, set[str]] = defaultdict(set)
        for row in rows:
            splits_by_value[row[field]].add(row["split"])
        if any(len(splits) > 1 for splits in splits_by_value.values()):
            fail(f"source {field} values cross dev/heldout splits")
    return {row["target_id"]: row for row in rows}


def assert_actual_single_edits(case_id: str, keys: str, edits: list[dict[str, object]]) -> None:
    previous = -1
    for edit in edits:
        start, end = edit["from"], edit["to"]
        replacement = edit["replace"]
        if start < 0 or start < previous or end != start + 1 or end > len(keys):
            fail(f"{case_id}: fixture edits are not non-overlapping single substitutions")
        if len(replacement) != 1 or replacement not in "abcdefghijklmnopqrstuvwxyz":
            fail(f"{case_id}: fixture replacement is not a lowercase ASCII byte")
        if replacement == keys[start]:
            fail(f"{case_id}: fixture contains a no-op edit")
        previous = end


def validate_boundary_fixture(case: dict[str, object]) -> None:
    category = case["category"]
    if category == "boundary/three-edits":
        if len(case["keys"]) < 12 or len(case["allowed_edits"]) != 3:
            fail(f"{case['case_id']}: three-edits fixture shape changed")
        if 4 * len(case["allowed_edits"]) > len(case["keys"]):
            fail(f"{case['case_id']}: three-edits fixture no longer satisfies density budget")
        if not case["keys"].islower() or not case["keys"].isascii():
            fail(f"{case['case_id']}: three-edits fixture keys are not lowercase ASCII")
        assert_actual_single_edits(case["case_id"], case["keys"], case["allowed_edits"])
        if replay(case["keys"], case["allowed_edits"]) != case["corrected_keys"]:
            fail(f"{case['case_id']}: three-edits corrected_keys is not the replay target")
    elif category == "boundary/dense-edits":
        if len(case["keys"]) != 7 or len(case["allowed_edits"]) != 2:
            fail(f"{case['case_id']}: dense-edits fixture shape changed")
        if 4 * len(case["allowed_edits"]) <= len(case["keys"]):
            fail(f"{case['case_id']}: dense-edits fixture no longer isolates edit density")
        assert_actual_single_edits(case["case_id"], case["keys"], case["allowed_edits"])
        if replay(case["keys"], case["allowed_edits"]) != case["corrected_keys"]:
            fail(f"{case['case_id']}: dense-edits corrected_keys is not the replay target")
    elif category == "boundary/transpose":
        if len(case["keys"]) < 8 or len(case["allowed_edits"]) != 2:
            fail(f"{case['case_id']}: transpose fixture shape changed")
        if 4 * len(case["allowed_edits"]) > len(case["keys"]):
            fail(f"{case['case_id']}: transpose fixture violates density budget")
        assert_actual_single_edits(case["case_id"], case["keys"], case["allowed_edits"])
        first, second = case["allowed_edits"]
        position = first["from"]
        if second["from"] != position + 1:
            fail(f"{case['case_id']}: transpose edits are not adjacent")
        if first["replace"] != case["keys"][position + 1] or second["replace"] != case["keys"][position]:
            fail(f"{case['case_id']}: transpose edits do not swap original neighbors")
        if replay(case["keys"], case["allowed_edits"]) != case["corrected_keys"]:
            fail(f"{case['case_id']}: transpose corrected_keys is not the replay target")


def validate_case(case: dict[str, object], sources: dict[str, dict[str, str]]) -> None:
    if set(case) != EXPECTED_FIELDS:
        fail(f"{case.get('case_id')}: schema fields differ")
    case_id = case["case_id"]
    if not isinstance(case_id, str) or not case_id:
        fail("case_id must be non-empty")
    source = sources.get(str(case["original_source"]))
    if source is None:
        fail(f"{case_id}: unknown original_source")
    if case["split"] != source["split"]:
        fail(f"{case_id}: split does not match source family")
    if case["scheme"] != source["group"]:
        fail(f"{case_id}: scheme does not match source group")
    if case["scheme"] not in {"quanpin", "xiaohe"}:
        fail(f"{case_id}: invalid scheme")
    if not isinstance(case["keys"], str) or not isinstance(case["corrected_keys"], str):
        fail(f"{case_id}: keys must be strings")
    if case["baseline_top1"] != "":
        fail(f"{case_id}: synthetic baseline must remain UNKNOWN (empty)")
    if case["evidence_kind"] != "synthetic_target":
        fail(f"{case_id}: evidence kind is not synthetic_target")
    if case["identity"] != IDENTITY:
        fail(f"{case_id}: identity revision mismatch")
    if not isinstance(case["allowed_edits"], list):
        fail(f"{case_id}: allowed_edits must be an array")
    for edit in case["allowed_edits"]:
        if set(edit) != EDIT_FIELDS:
            fail(f"{case_id}: edit schema mismatch")
        if type(edit["from"]) is not int or type(edit["to"]) is not int:
            fail(f"{case_id}: edit coordinates must be integers, not booleans")
        if not isinstance(edit["replace"], str):
            fail(f"{case_id}: edit replacement must be a string")

    if case["canonical_reading"] != source["canonical_reading"]:
        fail(f"{case_id}: canonical_reading differs from its frozen source")

    action = case["expected_action"]
    if action not in {"correct", "abstain"}:
        fail(f"{case_id}: invalid expected_action")
    if action == "correct":
        if not case["keys"].isascii() or not case["keys"].islower():
            fail(f"{case_id}: positive keys must be lowercase ASCII")
        if not case["corrected_keys"].isascii() or not case["corrected_keys"].islower():
            fail(f"{case_id}: positive corrected_keys must be lowercase ASCII")
        expected_keys = source_keys_for(source)
        if case["corrected_keys"] != expected_keys:
            fail(f"{case_id}: corrected_keys differs from frozen source encoding")
        if case["expected_text"] != source["text"]:
            fail(f"{case_id}: expected_text differs from frozen source text")
        edits = case["allowed_edits"]
        if len(edits) not in {1, 2}:
            fail(f"{case_id}: correction must have one or two edits")
        if not 4 <= len(case["keys"].encode()) <= 4096:
            fail(f"{case_id}: positive input key length outside 4..4096 bytes")
        if 4 * len(edits) > len(case["keys"]):
            fail(f"{case_id}: edit density exceeds the positive-case budget")
        previous = -1
        for edit in edits:
            start, end = edit["from"], edit["to"]
            replacement = edit["replace"]
            if start < 0 or start < previous or start > end or end > len(case["keys"]):
                fail(f"{case_id}: edits are not ascending, non-overlapping original coordinates")
            if end - start > 1 or len(replacement) > 1 or any(char not in "abcdefghijklmnopqrstuvwxyz" for char in replacement):
                fail(f"{case_id}: positive edit is not a single-byte a-z edit")
            if case["keys"][start:end] == replacement:
                fail(f"{case_id}: positive edit is a no-op")
            previous = end
        if replay(case["keys"], edits) != case["corrected_keys"]:
            fail(f"{case_id}: edit replay does not produce corrected_keys")
        if case["expected_top1"] != case["expected_text"]:
            fail(f"{case_id}: correct case top1 must equal expected_text")
        if not case["expected_text"]:
            fail(f"{case_id}: correct case must carry expected_text")
    else:
        if case["expected_top1"] != "" or case["expected_text"] != "":
            fail(f"{case_id}: abstention must not claim a top1 or generated text")

    if case["category"].startswith("boundary/"):
        validate_boundary_fixture(case)
    if case["category"] in {"substitution", "missing-key", "extra-key", "xiaohe"}:
        if action != "correct":
            fail(f"{case_id}: positive category must correct")
    if case["category"] == "clean" and (action != "abstain" or case["keys"] != case["corrected_keys"]):
        fail(f"{case_id}: clean case must abstain with unchanged keys")
    if case["category"] == "xiaohe" and case["scheme"] != "xiaohe":
        fail(f"{case_id}: xiaohe case has wrong scheme")
    if case["category"] == "pii" and "example.invalid" not in case["own_context"]:
        fail(f"{case_id}: PII case lacks reserved-domain fake witness")


def main() -> int:
    sources = load_sources()
    with CASES.open(encoding="utf-8") as handle:
        cases = [json.loads(line) for line in handle if line.strip()]
    if len(cases) != 600:
        fail(f"expected 600 cases, found {len(cases)}")
    ids = [case["case_id"] for case in cases]
    if len(set(ids)) != len(ids):
        fail("case_id values are not unique")
    for case in cases:
        validate_case(case, sources)

    category_counts = Counter(case["category"] for case in cases)
    if category_counts != EXPECTED_CATEGORY_COUNTS:
        fail(f"category counts differ: {category_counts}")
    split_counts = Counter(case["split"] for case in cases)
    if split_counts != Counter({"dev": 200, "heldout": 400}):
        fail(f"split counts differ: {split_counts}")
    group_counts = Counter(case["scheme"] for case in cases)
    if group_counts != Counter({"quanpin": 400, "xiaohe": 200}):
        fail(f"scheme counts differ: {group_counts}")

    source_splits = {source_id: source["split"] for source_id, source in sources.items()}
    family_splits: defaultdict[str, set[str]] = defaultdict(set)
    for case in cases:
        family_splits[case["original_source"]].add(case["split"])
    if any(len(splits) != 1 or source_splits[source_id] not in splits for source_id, splits in family_splits.items()):
        fail("a source family crosses split boundaries")

    sha256 = hashlib.sha256(CASES.read_bytes()).hexdigest()
    print(f"validated {len(cases)} cases")
    print(f"splits: {dict(sorted(split_counts.items()))}")
    print(f"categories: {dict(sorted(category_counts.items()))}")
    print(f"schemes: {dict(sorted(group_counts.items()))}")
    print(f"sha256: {sha256}")
    print("baseline: all UNKNOWN; evidence: all synthetic_target; calibration: disabled")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (AssertionError, KeyError, TypeError, ValueError) as error:
        print(f"validation failed: {error}", file=sys.stderr)
        raise SystemExit(1)
