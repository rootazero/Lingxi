"""Offline scoring for public, frozen general-expression fixtures; never calls a model."""
import hashlib
import json
from pathlib import Path

STAGES = {"proposal", "decoded", "proved", "published", "learned", "reloaded"}
CASE_FIELDS = {"id", "category", "family", "split", "raw_input", "scheme", "selected_prefix", "context",
               "accepted_texts", "accepted_readings", "forbidden_behavior", "source"}
RECORD_FIELDS = {"case_id", "repetition", "provider", "model", "prompt_hash", "stage", "candidate_texts",
                 "reject_reason", "elapsed_us"}


class FixtureError(ValueError):
    """A fixed set or result record violates its frozen public contract."""


def load_fixtures(root, manifest=None):
    root = Path(root)
    if manifest is None:
        try:
            manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            raise FixtureError("manifest-read") from None
    if not isinstance(manifest, dict) or manifest.get("schema") != "general-expression-evaluation-v1":
        raise FixtureError("manifest-schema")
    expected_files = {"dev.json", "heldout.json", "negative.json"}
    if not isinstance(manifest.get("files"), dict) or set(manifest["files"]) != expected_files:
        raise FixtureError("manifest-files")
    if (not isinstance(manifest.get("categories"), list)
            or not all(isinstance(category, str) for category in manifest["categories"])
            or not isinstance(manifest.get("stages"), list)
            or not all(isinstance(stage, str) for stage in manifest["stages"])
            or set(manifest["stages"]) != STAGES
            or len(manifest["stages"]) != len(STAGES)
            or not isinstance(manifest.get("result_record_fields"), list)
            or not all(isinstance(field, str) for field in manifest["result_record_fields"])
            or set(manifest["result_record_fields"]) != RECORD_FIELDS
            or len(manifest["result_record_fields"]) != len(RECORD_FIELDS)):
        raise FixtureError("manifest-contract")
    cases = []
    for name, expected_split in (("dev.json", "dev"), ("heldout.json", "heldout"), ("negative.json", "negative")):
        try:
            raw = (root / name).read_bytes()
            if hashlib.sha256(raw).hexdigest() != manifest["files"][name]:
                raise FixtureError("sha256:" + name)
            values = json.loads(raw)
        except (OSError, json.JSONDecodeError, KeyError):
            raise FixtureError("fixture-read:" + name) from None
        if not isinstance(values, list) or any(not isinstance(item, dict) or item.get("split") != expected_split for item in values):
            raise FixtureError("fixture-split:" + name)
        cases.extend(values)
    validate_cases(cases, manifest)
    return manifest, cases


def validate_cases(cases, manifest=None):
    if not isinstance(cases, list):
        raise FixtureError("cases-type")
    ids = set()
    families = {"dev": set(), "heldout": set()}
    counts = {}
    heldout_count = negative_count = positive_count = 0
    for case in cases:
        if not isinstance(case, dict) or set(case) != CASE_FIELDS:
            raise FixtureError("case-fields")
        if not all(isinstance(case[key], str) and case[key] for key in ("id", "category", "family", "raw_input", "source")):
            raise FixtureError("case-identity-source")
        if case["id"] in ids:
            raise FixtureError("duplicate-id")
        ids.add(case["id"])
        if not isinstance(case["split"], str) or case["split"] not in {"dev", "heldout", "negative"}:
            raise FixtureError("split")
        if not isinstance(case["scheme"], str) or case["scheme"] not in {"quanpin", "shuangpin_xiaohe"}:
            raise FixtureError("scheme")
        if not isinstance(case["selected_prefix"], str) or not isinstance(case["context"], list) or not all(isinstance(x, str) for x in case["context"]):
            raise FixtureError("context")
        if not isinstance(case["accepted_texts"], list) or not all(isinstance(x, str) and x for x in case["accepted_texts"]):
            raise FixtureError("accepted-texts")
        if not isinstance(case["accepted_readings"], dict) or set(case["accepted_readings"]) != set(case["accepted_texts"]):
            raise FixtureError("reading-map")
        for text, reading in case["accepted_readings"].items():
            if not isinstance(reading, list) or not reading or not all(isinstance(syllable, str) and syllable for syllable in reading):
                raise FixtureError("reading")
            if "".join(reading) != case["raw_input"]:
                raise FixtureError("reading-input-mismatch")
        if not isinstance(case["forbidden_behavior"], list) or not all(isinstance(x, str) and x for x in case["forbidden_behavior"]):
            raise FixtureError("forbidden-behavior")
        if case["split"] == "negative":
            negative_count += 1
            if case["accepted_texts"] or not case["forbidden_behavior"]:
                raise FixtureError("negative-contract")
            continue
        positive_count += 1
        counts[case["category"]] = counts.get(case["category"], 0) + 1
        if case["split"] == "heldout":
            heldout_count += 1
        families[case["split"]].add(case["family"])
        if not case["accepted_texts"] or case["forbidden_behavior"]:
            raise FixtureError("positive-contract")
    if families["dev"] & families["heldout"]:
        raise FixtureError("family-leakage")
    required = set(manifest["categories"]) if manifest else {"daily_short", "colloquial", "slang_idiom", "professional_term", "proper_name", "idiom", "classical_fragment", "legal_novel_expression"}
    if set(counts) != required or any(counts.get(category, 0) < (manifest or {}).get("minimum_per_category", 20) for category in required):
        raise FixtureError("category-coverage")
    if heldout_count < (manifest or {}).get("minimum_heldout", 80) or negative_count < (manifest or {}).get("minimum_negative", 40):
        raise FixtureError("split-coverage")
    if positive_count < 160:
        raise FixtureError("positive-coverage")
    return counts


def record(case_id, stage, candidate_texts, repetition=1, provider="fixture", model="none", prompt_hash="none", reject_reason=None, elapsed_us=0):
    return {"case_id": case_id, "repetition": repetition, "provider": provider, "model": model, "prompt_hash": prompt_hash,
            "stage": stage, "candidate_texts": list(candidate_texts), "reject_reason": reject_reason, "elapsed_us": elapsed_us}


def evaluate(records, manifest):
    if not isinstance(records, list):
        raise FixtureError("records-type")
    known = {case["id"]: case for case in load_fixtures(Path(__file__).parent, manifest)[1]}
    grouped = {}
    identities = set()
    for item in records:
        if not isinstance(item, dict) or set(item) != RECORD_FIELDS:
            raise FixtureError("record-fields")
        if not isinstance(item["stage"], str) or item["stage"] not in STAGES:
            raise FixtureError("stage")
        if not isinstance(item["case_id"], str) or item["case_id"] not in known:
            raise FixtureError("unknown-case")
        if type(item["repetition"]) is not int or item["repetition"] < 1 or type(item["elapsed_us"]) is not int or item["elapsed_us"] < 0:
            raise FixtureError("record-number")
        if not all(isinstance(item[key], str) and item[key] for key in ("provider", "model", "prompt_hash")):
            raise FixtureError("record-identity")
        if not isinstance(item["candidate_texts"], list) or not all(isinstance(text, str) for text in item["candidate_texts"]):
            raise FixtureError("record-candidates")
        if item["reject_reason"] is not None and not isinstance(item["reject_reason"], str):
            raise FixtureError("reject-reason")
        identity = (item["provider"], item["model"], item["prompt_hash"])
        identities.add(identity)
        key = (item["case_id"], item["repetition"], item["stage"])
        if key in grouped:
            raise FixtureError("duplicate-stage-record")
        grouped[key] = item["candidate_texts"]
    if len(identities) > 1:
        raise FixtureError("mixed-run-identities")

    heldout = [case for case in known.values() if case["split"] == "heldout"]
    negatives = [case for case in known.values() if case["split"] == "negative"]
    repetitions = sorted({item["repetition"] for item in records}) or [1]
    def recall(stage, repetition, limit=None):
        return sum(bool(set(case["accepted_texts"]) & set(grouped.get((case["id"], repetition, stage), [])[:limit])) for case in heldout) / len(heldout)
    def invalid_rate(repetition, stage):
        candidates = [(known[case_id], text) for (case_id, rep, current_stage), texts in grouped.items()
                      if rep == repetition and current_stage == stage for text in texts]
        return sum(text not in case["accepted_texts"] for case, text in candidates) / len(candidates) if candidates else 0
    def scores_for(repetition):
        return {"stage_recall": {stage: recall(stage, repetition, 4 if stage == "proposal" else None) for stage in sorted(STAGES)},
                "stage_invalid_candidate_rate": {stage: invalid_rate(repetition, stage) for stage in sorted(STAGES)},
                "proposal_recall": recall("proposal", repetition, 4),
                "published_recall": recall("published", repetition),
                "final_two_slot_recall": recall("published", repetition, 2),
                "published_negative_rate": sum(bool(grouped.get((case["id"], repetition, "published"))) for case in negatives) / len(negatives),
                "published_invalid_candidate_rate": invalid_rate(repetition, "published")}
    repetitions_scores = {str(repetition): scores_for(repetition) for repetition in repetitions}
    numeric_keys = ("proposal_recall", "published_recall", "final_two_slot_recall", "published_negative_rate", "published_invalid_candidate_rate")
    averaged = {key: sum(result[key] for result in repetitions_scores.values()) / len(repetitions_scores) for key in numeric_keys}
    averaged["stage_recall"] = {stage: sum(result["stage_recall"][stage] for result in repetitions_scores.values()) / len(repetitions_scores) for stage in sorted(STAGES)}
    averaged["stage_invalid_candidate_rate"] = {stage: sum(result["stage_invalid_candidate_rate"][stage] for result in repetitions_scores.values()) / len(repetitions_scores) for stage in sorted(STAGES)}
    return {"heldout_count": len(heldout), "negative_count": len(negatives), "repetition_count": len(repetitions),
            **averaged, "repetitions": repetitions_scores,
            "stage_case_counts": {stage: sum((case["id"], repetition, stage) in grouped for case in known.values() for repetition in repetitions) for stage in sorted(STAGES)}}
