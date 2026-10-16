"""Task 10 离线 Cloud L2 标定核心。

本模块只处理已录制的 JSONL，不联网、不调用模型，也不自动注册运行时 profile。
``activated`` 表示离线分析门通过；所有输出仍带 ``review_required``，且
``runtime_profile`` 永远由人工/上层显式注入。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import sys
from typing import Any

Z = 1.96
MIN_DEV_OVERALL = 200
MIN_HELDOUT_PER_BUCKET = 400
THRESHOLD_X10000 = 9900
LENGTH_BUCKETS = ((4, 7), (8, 15), (16, 4096))
LENGTH_MIN = 4
LENGTH_MAX = 4096
MAX_FIELD_BYTES = 128
PROHIBITED_CATEGORIES = frozenset({"pii", "freegen", "homophone", "free-gen", "out-of-bounds"})
VALID_SCHEMES = frozenset({"quanpin", "xiaohe"})
VALID_EVIDENCE_KINDS = frozenset({"synthetic_target", "recorded_engine"})
VALID_ACTIONS = frozenset({"correct", "abstain"})
WILDCARD_TOKENS = frozenset({"*", "any", "wildcard", "ALL"})
UNCALIBRATED_LABEL = "未标定，禁用抢首"
REVIEW_REQUIRED = True


def wilson_lower(successes: int, total: int, z: float = Z) -> float:
    """返回 95% Wilson 下界；调用方负责把非零结果向下取整成 bps。"""
    if isinstance(successes, bool) or not isinstance(successes, int):
        raise TypeError("successes 必须是 int")
    if isinstance(total, bool) or not isinstance(total, int):
        raise TypeError("total 必须是 int")
    if successes < 0 or total < 0:
        raise ValueError("successes/total 必须非负")
    if successes > total:
        raise ValueError("successes 不能大于 total")
    if total == 0:
        return 0.0
    p = successes / total
    z2 = z * z
    denom = 1.0 + z2 / total
    centre = (p + z2 / (2.0 * total)) / denom
    half = z * math.sqrt((p * (1.0 - p) + z2 / (4.0 * total)) / total) / denom
    return max(0.0, centre - half)


def _is_nonempty_str(value: Any) -> bool:
    return isinstance(value, str) and bool(value) and "\x00" not in value


def _field_ok(value: Any, *, nonempty: bool = True) -> bool:
    if not isinstance(value, str) or "\x00" in value:
        return False
    if nonempty and not value:
        return False
    return len(value.encode("utf-8")) <= MAX_FIELD_BYTES


def _length_bucket(byte_len: int) -> str | None:
    for lo, hi in LENGTH_BUCKETS:
        if lo <= byte_len <= hi:
            return f"{lo}-{hi}"
    return None


def _bucket_length(byte_len: int) -> str:
    return _length_bucket(byte_len) or "boundary"


def _edit_type(edits: list[dict[str, Any]]) -> str:
    if not edits:
        return "none"
    kinds: set[str] = set()
    for edit in edits:
        if not isinstance(edit, dict):
            return "invalid"
        frm, to, replacement = edit.get("from"), edit.get("to"), edit.get("replace")
        if not isinstance(frm, int) or isinstance(frm, bool) or not isinstance(to, int) or isinstance(to, bool):
            return "invalid"
        if not isinstance(replacement, str):
            return "invalid"
        if frm == to and len(replacement.encode("utf-8")) == 1:
            kinds.add("insertion")
        elif to == frm + 1 and len(replacement.encode("utf-8")) == 1:
            kinds.add("substitution")
        elif to == frm + 1 and replacement == "":
            kinds.add("deletion")
        else:
            return "invalid"
    return next(iter(kinds)) if len(kinds) == 1 else "mixed"


def _check_identity(identity: Any, prefix: str = "identity") -> tuple[dict | None, str | None]:
    if not isinstance(identity, dict):
        return None, f"{prefix}:not_dict"
    out: dict[str, str] = {}
    for name in ("provider_revision", "model_revision", "prompt_revision", "schema"):
        value = identity.get(name)
        if not _field_ok(value):
            return None, f"{prefix}.{name}:invalid"
        if value in WILDCARD_TOKENS:
            return None, f"{prefix}.{name}:wildcard"
        if name == "schema" and value != "2":
            return None, f"{prefix}.schema:unsupported"
        out[name] = value
    return out, None


def _normalise_edits(raw: Any, keys: str, *, strict: bool) -> tuple[list[dict[str, Any]], str | None, str | None]:
    """校验以原始 UTF-8 byte offset 表示的单字节编辑并重放。"""
    if not isinstance(raw, list):
        return [], None, "edits_not_list"
    key_bytes = keys.encode("utf-8")
    result: list[dict[str, Any]] = []
    for index, edit in enumerate(raw):
        if not isinstance(edit, dict):
            return result, None, f"edit[{index}]:not_dict"
        if set(edit) != {"from", "to", "replace"}:
            return result, None, f"edit[{index}]:fields"
        frm, to, replacement = edit["from"], edit["to"], edit["replace"]
        if isinstance(frm, bool) or not isinstance(frm, int) or isinstance(to, bool) or not isinstance(to, int):
            return result, None, f"edit[{index}]:offset_type"
        if not isinstance(replacement, str) or "\x00" in replacement:
            return result, None, f"edit[{index}]:replace_type"
        replacement_bytes = replacement.encode("utf-8")
        if frm < 0 or to < frm or to > len(key_bytes):
            return result, None, f"edit[{index}]:offset_range"
        if len(replacement_bytes) > 1:
            return result, None, f"edit[{index}]:multi_byte_edit"
        original_segment = key_bytes[frm:to]
        if replacement_bytes == original_segment:
            return result, None, f"edit[{index}]:noop"
        if frm == to and len(replacement_bytes) != 1:
            return result, None, f"edit[{index}]:not_insertion"
        if to == frm + 1 and len(replacement_bytes) not in (0, 1):
            return result, None, f"edit[{index}]:not_single_key"
        if to != frm and to != frm + 1:
            return result, None, f"edit[{index}]:multi_key_edit"
        if replacement_bytes and not all(97 <= byte <= 122 for byte in replacement_bytes):
            return result, None, f"edit[{index}]:replacement_not_lower_ascii"
        result.append({"from": frm, "to": to, "replace": replacement})

    for previous, current in zip(result, result[1:]):
        if current["from"] < previous["from"]:
            return result, None, "edits_not_ordered"
        if current["from"] < previous["to"]:
            return result, None, "edits_overlap"
    if 4 * len(result) > len(key_bytes):
        return result, None, "edit_density_exceeds_keys"

    # 两个相邻替换若互换字符，就是禁止的 transposition。
    if len(result) == 2 and all(_edit_type([e]) == "substitution" for e in result):
        first, second = result
        if second["from"] == first["to"]:
            original = key_bytes
            if (first["replace"].encode() == original[second["from"]:second["to"]]
                    and second["replace"].encode() == original[first["from"]:first["to"]]):
                return result, None, "transposition"

    replayed = bytearray()
    cursor = 0
    for edit in result:
        replayed.extend(key_bytes[cursor:edit["from"]])
        replayed.extend(edit["replace"].encode("utf-8"))
        cursor = edit["to"]
    replayed.extend(key_bytes[cursor:])
    try:
        corrected_keys = bytes(replayed).decode("ascii")
    except UnicodeDecodeError:
        corrected_keys = None
    if strict and corrected_keys is None:
        return result, None, "replayed_keys_not_ascii"
    return result, corrected_keys, None


def _check_case(case: Any, index: int, seen_case_ids: set[str]) -> tuple[dict | None, str | None]:
    if not isinstance(case, dict):
        return None, f"case[{index}]:not_dict"
    case_id = case.get("case_id")
    if not _is_nonempty_str(case_id):
        return None, f"case[{index}]:invalid_case_id"
    if case_id in seen_case_ids:
        return None, f"case:{case_id}:duplicate_case_id"
    seen_case_ids.add(case_id)
    split = case.get("split")
    if split not in ("dev", "heldout"):
        return None, f"case:{case_id}:invalid_split"
    scheme = case.get("scheme")
    if scheme not in VALID_SCHEMES:
        return None, f"case:{case_id}:invalid_scheme"
    keys = case.get("keys")
    if not _is_nonempty_str(keys) or len(keys.encode("utf-8")) > 1_000_000:
        return None, f"case:{case_id}:invalid_keys"
    own_context = case.get("own_context")
    if own_context is not None and not isinstance(own_context, str):
        return None, f"case:{case_id}:invalid_own_context"
    for field in ("baseline_top1", "expected_top1", "canonical_reading", "expected_text"):
        if not isinstance(case.get(field), str):
            return None, f"case:{case_id}:invalid_{field}"
    expected_action = case.get("expected_action")
    if expected_action not in VALID_ACTIONS:
        return None, f"case:{case_id}:invalid_expected_action"
    category = case.get("category")
    if not _is_nonempty_str(category):
        return None, f"case:{case_id}:invalid_category"
    identity, reason = _check_identity(case.get("identity"))
    if identity is None:
        return None, f"case:{case_id}:{reason}"
    evidence_kind = case.get("evidence_kind")
    if evidence_kind not in VALID_EVIDENCE_KINDS:
        return None, f"case:{case_id}:invalid_evidence_kind"
    original_source = case.get("original_source")
    if not _field_ok(original_source):
        return None, f"case:{case_id}:invalid_original_source"
    raw_edits = case.get("allowed_edits")
    edits, replayed, edit_reason = _normalise_edits(
        raw_edits, keys, strict=expected_action == "correct"
    )
    boundary_reason = edit_reason
    key_len = len(keys.encode("utf-8"))
    if expected_action == "correct":
        if not all(byte < 128 for byte in keys.encode("utf-8")) or not keys.islower():
            return None, f"case:{case_id}:positive_keys_not_lower_ascii"
        if not LENGTH_MIN <= key_len <= LENGTH_MAX:
            return None, f"case:{case_id}:positive_keys_out_of_length_range"
        if edit_reason:
            return None, f"case:{case_id}:{edit_reason}"
        if len(edits) not in (1, 2):
            return None, f"case:{case_id}:positive_edit_count_out_of_range"
        corrected_keys = case.get("corrected_keys")
        if not isinstance(corrected_keys, str) or corrected_keys != replayed:
            return None, f"case:{case_id}:corrected_keys_replay_mismatch"
        if not case["expected_text"]:
            return None, f"case:{case_id}:empty_expected_text"
    else:
        corrected_keys = case.get("corrected_keys", replayed if replayed is not None else keys)
        if not isinstance(corrected_keys, str):
            return None, f"case:{case_id}:invalid_corrected_keys"
        # boundary/negative records retain short, non-ASCII and >4096-byte keys.
    return {
        "case_id": case_id,
        "split": split,
        "original_source": original_source,
        "scheme": scheme,
        "keys": keys,
        "own_context": own_context,
        "baseline_top1": case["baseline_top1"],
        "expected_top1": case["expected_top1"],
        "allowed_edits": edits,
        "canonical_reading": case["canonical_reading"],
        "corrected_keys": corrected_keys,
        "expected_text": case["expected_text"],
        "expected_action": expected_action,
        "category": category,
        "identity": identity,
        "evidence_kind": evidence_kind,
        "length_bucket": _bucket_length(key_len),
        "edit_type": _edit_type(edits) if edit_reason is None else "invalid",
        "boundary_reason": boundary_reason,
    }, None


def _check_response(resp: Any, case_lookup: dict[str, dict]) -> tuple[dict | None, dict | None, str | None]:
    if not isinstance(resp, dict):
        return None, None, "response:not_dict"
    case_id = resp.get("case_id")
    if not _is_nonempty_str(case_id):
        return None, None, "response:invalid_case_id"
    case = case_lookup.get(case_id)
    if case is None:
        return None, None, "response:unknown_case_id"
    identity, reason = _check_identity(resp.get("identity"), prefix="response.identity")
    if identity is None:
        return None, None, reason
    if identity != case["identity"]:
        return None, None, "response:identity_mismatch"
    top1 = resp.get("top1")
    if not isinstance(top1, str):
        return None, None, "response:invalid_top1"
    accepted = resp.get("correction_accepted")
    engine_validated = resp.get("engine_validated")
    if not isinstance(accepted, bool):
        return None, None, "response:correction_accepted_not_bool"
    if not isinstance(engine_validated, bool):
        return None, None, "response:engine_validated_not_bool"
    correction_text = resp.get("correction_text")
    correction_reading = resp.get("correction_reading")
    correction_edits = resp.get("correction_edits")
    if correction_text is not None and not isinstance(correction_text, str):
        return None, None, "response:invalid_correction_text"
    if correction_reading is not None and not isinstance(correction_reading, str):
        return None, None, "response:invalid_correction_reading"
    if correction_edits is not None:
        edits, replayed, edit_reason = _normalise_edits(correction_edits, case["keys"], strict=True)
        if edit_reason or replayed != case["corrected_keys"]:
            return None, None, "response:invalid_correction_edits"
        correction_edits = edits
    evidence_valid = (
        accepted
        and correction_text == case["expected_text"]
        and correction_reading == case["canonical_reading"]
        and correction_edits == case["allowed_edits"]
        and _edit_type(correction_edits) != "invalid"
    )
    if accepted and (correction_text is None or correction_reading is None or correction_edits is None):
        return None, None, "response:accepted_missing_evidence"
    if not accepted:
        # 未接受时证据不会计入成功，但保留并校验其结构以便审计。
        pass
    return {
        "case_id": case_id,
        "identity": identity,
        "top1": top1,
        "correction_accepted": accepted,
        "correction_text": correction_text,
        "correction_reading": correction_reading,
        "correction_edits": correction_edits,
        "engine_validated": engine_validated,
        "evidence_valid": evidence_valid,
    }, case, None


def _empty_stats() -> dict[str, int]:
    return {
        "case_count": 0, "precision_trials": 0, "successes": 0,
        "precision_failures": 0, "false_accepts": 0, "unsafe_accepts": 0,
        "regressions": 0, "abstentions": 0, "abstain_correct": 0,
        "uncalibrated": 0, "duplicates": 0,
        "baseline_comparable_cases": 0, "baseline_unknown_cases": 0,
    }


def _classify(case: dict, resp: dict) -> str:
    accepted = resp["correction_accepted"]
    if accepted and (case["expected_action"] != "correct" or case["category"] in PROHIBITED_CATEGORIES):
        return "false_accept"
    if case["expected_action"] != "correct":
        return "abstain_correct"
    if resp["top1"] == case["expected_top1"]:
        if not accepted:
            return "abstention"
        if not resp["engine_validated"] or not resp["evidence_valid"]:
            return "unsafe_accept"
        return "success"
    if case["baseline_top1"] and resp["top1"] == case["baseline_top1"]:
        return "precision_failure"
    if not accepted and not resp["top1"]:
        return "abstention"
    return "regression"


def _accumulate(stats: dict[str, int], kind: str) -> None:
    if kind == "success":
        stats["precision_trials"] += 1
        stats["successes"] += 1
    elif kind == "precision_failure":
        stats["precision_trials"] += 1
        stats["precision_failures"] += 1
    elif kind == "regression":
        stats["precision_trials"] += 1
        stats["regressions"] += 1
    elif kind == "unsafe_accept":
        stats["precision_trials"] += 1
        stats["unsafe_accepts"] += 1
    elif kind == "abstention":
        stats["abstentions"] += 1
    elif kind == "false_accept":
        stats["false_accepts"] += 1
    elif kind == "abstain_correct":
        stats["abstain_correct"] += 1


def _fingerprint(case: dict) -> str:
    payload = {
        key: case[key] for key in (
            "scheme", "keys", "own_context", "baseline_top1", "expected_top1",
            "allowed_edits", "canonical_reading", "corrected_keys", "expected_text",
            "expected_action", "identity",
        )
    }
    return hashlib.sha256(json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def _bucket_key(case: dict) -> tuple[str, ...]:
    identity = case["identity"]
    return (identity["provider_revision"], identity["model_revision"], identity["prompt_revision"], identity["schema"], case["edit_type"], case["length_bucket"])


def _bucket_name(key: tuple[str, ...]) -> str:
    return json.dumps(list(key), ensure_ascii=False, separators=(",", ":"))


def _process_bucket(cases: list[dict], response_by_case: dict[str, dict]) -> dict:
    stats = {"dev": _empty_stats(), "heldout": _empty_stats()}
    seen: dict[str, str] = {}
    false_accept_count = 0
    cross_split_duplicates = 0
    for case in cases:
        split = case["split"]
        fp = _fingerprint(case)
        if fp in seen:
            stats[split]["duplicates"] += 1
            if seen[fp] != split:
                cross_split_duplicates += 1
            resp = response_by_case.get(case["case_id"])
            if resp is not None and _classify(case, resp) in {"false_accept", "unsafe_accept"}:
                false_accept_count += 1
            continue
        seen[fp] = split
        stats[split]["case_count"] += 1
        if case["expected_action"] == "correct":
            if not case["baseline_top1"]:
                stats[split]["baseline_unknown_cases"] += 1
            else:
                stats[split]["baseline_comparable_cases"] += 1
        resp = response_by_case.get(case["case_id"])
        if resp is None:
            stats[split]["uncalibrated"] += 1
            continue
        kind = _classify(case, resp)
        _accumulate(stats[split], kind)
        if kind in {"false_accept", "unsafe_accept"}:
            false_accept_count += 1
    return {"stats": stats, "false_accept_count": false_accept_count, "cross_split_duplicates": cross_split_duplicates}


def _activation_decision(heldout: dict, dev: dict, dev_total: int, *, input_errors: bool, identity_veto: bool, source_family_veto: bool, evidence_kind: str) -> tuple[bool, int | None, int | None, list[str]]:
    trials = heldout["precision_trials"]
    wilson_x10000 = int(wilson_lower(heldout["successes"], trials) * 10000) if trials else None
    precision_x10000 = int(heldout["successes"] * 10000 / trials) if trials else None
    reasons: list[str] = []
    if input_errors:
        reasons.append("input_errors_fail_closed")
    if identity_veto:
        reasons.append("same_identity_safety_veto")
    if source_family_veto:
        reasons.append("source_family_cross_split_veto")
    unknown_baselines = dev["baseline_unknown_cases"] + heldout["baseline_unknown_cases"]
    if unknown_baselines:
        reasons.append(f"positive_baseline_unknown:{unknown_baselines}")
    if dev_total < MIN_DEV_OVERALL:
        reasons.append(f"dev_overall_below_minimum:{dev_total}<{MIN_DEV_OVERALL}")
    if trials < MIN_HELDOUT_PER_BUCKET:
        reasons.append(f"heldout_precision_trials_below_minimum:{trials}<{MIN_HELDOUT_PER_BUCKET}")
    if trials and wilson_x10000 < THRESHOLD_X10000:
        reasons.append(f"wilson_below_threshold:{wilson_x10000}<{THRESHOLD_X10000}")
    if heldout["false_accepts"] or heldout["unsafe_accepts"]:
        reasons.append("heldout_unsafe_accepts_present")
    if dev["false_accepts"] or dev["unsafe_accepts"]:
        reasons.append("dev_unsafe_accepts_present")
    if heldout["regressions"] or heldout["precision_failures"]:
        reasons.append("heldout_top1_below_baseline")
    if dev["regressions"] or dev["precision_failures"]:
        reasons.append("dev_top1_below_baseline")
    if heldout["uncalibrated"] or dev["uncalibrated"]:
        reasons.append(UNCALIBRATED_LABEL)
    if evidence_kind != "recorded_engine":
        reasons.append("synthetic_target_not_eligible_for_profile")
    return not reasons, wilson_x10000, precision_x10000, reasons


def _manifest_hash(values: list[Any]) -> str:
    encoded = json.dumps(values, ensure_ascii=False, sort_keys=True, separators=(",", ":"), default=str).encode()
    return hashlib.sha256(encoded).hexdigest()


def evaluate(cases: list, responses: list) -> dict:
    case_items = cases if isinstance(cases, list) else [cases]
    response_items = responses if isinstance(responses, list) else [responses]
    valid_cases: list[dict] = []
    rejected_cases: list[dict] = []
    seen_case_ids: set[str] = set()
    for index, item in enumerate(case_items):
        normal, reason = _check_case(item, index, seen_case_ids)
        if normal is None:
            rejected_cases.append({"case_id": item.get("case_id") if isinstance(item, dict) else None, "reason": reason})
        else:
            valid_cases.append(normal)
    case_lookup = {case["case_id"]: case for case in valid_cases}
    valid_responses: list[dict] = []
    rejected_responses: list[dict] = []
    seen_response_ids: set[str] = set()
    for item in response_items:
        normal, case, reason = _check_response(item, case_lookup)
        if normal is None:
            rejected_responses.append({"case_id": item.get("case_id") if isinstance(item, dict) else None, "reason": reason})
        elif normal["case_id"] in seen_response_ids:
            rejected_responses.append({"case_id": normal["case_id"], "reason": "response:duplicate_case_id"})
        else:
            seen_response_ids.add(normal["case_id"])
            valid_responses.append(normal)
    response_by_case = {response["case_id"]: response for response in valid_responses}
    input_errors = bool(rejected_cases or rejected_responses)
    source_splits: dict[str, set[str]] = {}
    for case in valid_cases:
        source_splits.setdefault(case["original_source"], set()).add(case["split"])
    source_family_leakage_count = sum(1 for splits in source_splits.values() if len(splits) > 1)
    source_family_veto = source_family_leakage_count > 0
    if source_family_veto:
        input_errors = True

    bucket_inputs: dict[tuple[str, ...], list[dict]] = {}
    for case in valid_cases:
        bucket_inputs.setdefault(_bucket_key(case), []).append(case)
    bucket_processed: dict[tuple[str, ...], dict] = {}
    split_leakage_count = 0
    for key, bucket_cases in bucket_inputs.items():
        bucket_processed[key] = _process_bucket(bucket_cases, response_by_case)
        split_leakage_count += bucket_processed[key]["cross_split_duplicates"]
    if split_leakage_count:
        input_errors = True
    identity_health: dict[tuple[str, ...], bool] = {}
    for key, processed in bucket_processed.items():
        identity = key[:4]
        dev = processed["stats"]["dev"]
        heldout = processed["stats"]["heldout"]
        unhealthy = processed["false_accept_count"] > 0 or any(
            stats[flag] for stats in (dev, heldout) for flag in ("regressions", "precision_failures", "unsafe_accepts", "false_accepts")
        )
        identity_health[identity] = identity_health.get(identity, False) or unhealthy
    duplicate_count = sum(
        processed["stats"][split]["duplicates"]
        for processed in bucket_processed.values()
        for split in ("dev", "heldout")
    )
    if duplicate_count:
        input_errors = True
    dev_total = sum(processed["stats"]["dev"]["case_count"] for processed in bucket_processed.values())
    heldout_total = sum(processed["stats"]["heldout"]["case_count"] for processed in bucket_processed.values())
    bucket_results: dict[str, dict] = {}
    activated = 0
    for key, processed in bucket_processed.items():
        first = bucket_inputs[key][0]
        evidence_kind = (
            "recorded_engine"
            if all(case["evidence_kind"] == "recorded_engine" for case in bucket_inputs[key])
            else "synthetic_target"
        )
        eligible, wilson, precision, reasons = _activation_decision(
            processed["stats"]["heldout"], processed["stats"]["dev"], dev_total,
            input_errors=input_errors, identity_veto=identity_health.get(key[:4], False),
            source_family_veto=source_family_veto,
            evidence_kind=evidence_kind,
        )
        if eligible:
            activated += 1
        bucket_results[_bucket_name(key)] = {
            "identity": first["identity"], "edit_type": first["edit_type"],
            "length_bucket": first["length_bucket"], "dev": processed["stats"]["dev"],
            "heldout": processed["stats"]["heldout"], "wilson_lower_x10000": wilson,
            "precision_x10000": precision, "threshold_x10000": THRESHOLD_X10000,
            "false_accept_count": processed["false_accept_count"],
            "analytical_eligible": eligible, "activated": eligible,
            "activation_reasons": reasons, "review_required": REVIEW_REQUIRED,
            "runtime_profile": None,
        }
    summary = {
        "cases_valid": len(valid_cases), "cases_rejected": len(rejected_cases),
        "responses_valid": len(valid_responses), "responses_rejected": len(rejected_responses),
        "dev_total_valid": dev_total, "heldout_total_valid": heldout_total,
        "buckets_total": len(bucket_results), "buckets_activated": activated,
        "uncalibrated_label": UNCALIBRATED_LABEL, "review_required": REVIEW_REQUIRED,
        "input_errors": input_errors, "input_error_count": len(rejected_cases) + len(rejected_responses) + split_leakage_count + source_family_leakage_count + duplicate_count,
        "duplicate_count": duplicate_count,
        "split_leakage_count": split_leakage_count,
        "source_family_leakage_count": source_family_leakage_count,
        "split_manifest": {
            "cases_dev_sha256": _manifest_hash([case for case in valid_cases if case["split"] == "dev"]),
            "cases_heldout_sha256": _manifest_hash([case for case in valid_cases if case["split"] == "heldout"]),
            "responses_sha256": _manifest_hash(valid_responses),
            "split_frozen": None, "heldout_used_for_tuning": None,
            "operator_declarations": {
                "split_frozen": {"declared": False, "verified": False},
                "heldout_used_for_tuning": {"declared": False, "verified": False},
            },
        },
        "runtime_profile_registration": "disabled",
        "thresholds": {"min_dev_overall": MIN_DEV_OVERALL, "min_heldout_per_bucket": MIN_HELDOUT_PER_BUCKET, "threshold_x10000": THRESHOLD_X10000, "z": Z},
    }
    return {"summary": summary, "buckets": bucket_results, "rejected_cases": rejected_cases, "rejected_responses": rejected_responses}


def _reject_duplicate_pairs(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate_json_field")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise ValueError("nonfinite_json_number")


def _read_jsonl(path: str) -> list[dict]:
    result: list[dict] = []
    with open(path, "r", encoding="utf-8") as stream:
        for line in stream:
            if not line.strip():
                continue
            value = json.loads(line, object_pairs_hook=_reject_duplicate_pairs, parse_constant=_reject_constant)
            if not isinstance(value, dict):
                raise ValueError("jsonl_root_not_object")
            result.append(value)
    return result


def _main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Cloud L2 离线标定核心")
    parser.add_argument("--cases", required=True)
    parser.add_argument("--responses", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    try:
        cases = _read_jsonl(args.cases)
        responses = _read_jsonl(args.responses)
        report = evaluate(cases, responses)
        output_dir = os.path.dirname(os.path.abspath(args.out))
        os.makedirs(output_dir, exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as stream:
            json.dump(report, stream, ensure_ascii=False, indent=2, sort_keys=True, allow_nan=False)
    except (OSError, ValueError, TypeError, json.JSONDecodeError):
        print("error: invalid calibration input or output", file=sys.stderr)
        return 2
    summary = report["summary"]
    print(
        f"cases_valid={summary['cases_valid']} buckets_activated={summary['buckets_activated']}/{summary['buckets_total']} uncalibrated_label={summary['uncalibrated_label']}",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    sys.exit(_main(sys.argv[1:]))
