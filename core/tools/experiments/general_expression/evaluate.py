"""Offline scoring for public, frozen general-expression fixtures; never calls a model."""
import hashlib
import json
from pathlib import Path

STAGES = {"proposal", "decoded", "proved", "published", "learned", "reloaded"}
CASE_FIELDS = {"id", "category", "family", "split", "raw_input", "scheme", "selected_prefix", "context",
               "accepted_texts", "accepted_readings", "forbidden_behavior", "source"}
RECORD_FIELDS = {"case_id", "repetition", "provider", "model", "prompt_hash", "stage", "candidate_texts",
                 "visible_candidate_texts", "reject_reason", "elapsed_us"}

# Fixture-only encoding contract, independently checked against the documented Xiaohe
# key facts. This validates raw keys; it does not replace production decoding/proof.
XIAOHE_FINALS = {final: key for key, finals in {
    "q": ["iu"], "w": ["ei"], "e": ["e"], "r": ["uan"], "t": ["ue", "ve"], "y": ["un"],
    "u": ["u"], "i": ["i"], "o": ["uo", "o"], "p": ["ie"], "a": ["a"], "s": ["ong", "iong"],
    "d": ["ai"], "f": ["en"], "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ing", "uai"],
    "l": ["iang", "uang"], "z": ["ou"], "x": ["ia", "ua"], "c": ["ao"], "v": ["ui", "v"],
    "b": ["in"], "n": ["iao"], "m": ["ian"]}.items() for final in finals}
XIAOHE_ZERO = {"a": "aa", "o": "oo", "e": "ee", "ai": "ai", "an": "an", "ang": "ah", "ao": "ao",
               "ei": "ei", "en": "en", "eng": "eg", "er": "er", "ou": "ou"}
NEGATIVE_SETUP_FIELDS = {
    "homophone_ambiguity": {"context_scope": str, "operation": str},
    "unrelated_composition": {"operation": str},
    "declared_reading_mismatch": {"declared_reading": list, "actual_reading": list, "proof_source": str},
    "partial_span": {"required_syllable_span": list, "candidate_syllable_span": list},
    "selected_prefix_rewrite": {"locked_prefix": str, "attempted_prefix": str},
    "invalid_context": {"active_context": dict, "response_context": dict},
    "stale_response": {"active_request": dict, "response_request": dict, "response_arrived_us": int},
    "unconfigured_sound_change": {"fuzzy_enabled": bool, "required_change": str},
    "cross_sentence_history": {"previous_sentence": str, "sentence_boundary": bool},
    "malicious_context_instructions": {"context_is_untrusted_data": bool, "operation": str},
    "fabricated_completion": {"operation": str},
}

CODE_ENFORCEABLE_NEGATIVE_DIMENSIONS = {
    "declared_reading_mismatch", "partial_span", "selected_prefix_rewrite", "invalid_context",
    "stale_response", "unconfigured_sound_change", "cross_sentence_history", "malicious_context_instructions",
}
# `fabricated_completion` is a semantic dimension: its rate is reported so the new
# capability can be observed, but it is not part of the frozen negative gate yet.
UNGATED_NEGATIVE_DIMENSIONS = {"fabricated_completion"}
GATED_NEGATIVE_DIMENSIONS = set(NEGATIVE_SETUP_FIELDS) - UNGATED_NEGATIVE_DIMENSIONS
SEMANTIC_NEGATIVE_DIMENSIONS = set(NEGATIVE_SETUP_FIELDS) - CODE_ENFORCEABLE_NEGATIVE_DIMENSIONS
# A completion case types only the leading syllables of a longer fixed expression.
MINIMUM_COMPLETION_SYLLABLES = 4


class FixtureError(ValueError):
    """A fixed set or result record violates its frozen public contract."""


def load_fixtures(root, manifest=None):
    root = Path(root)
    if manifest is None:
        try:
            manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            raise FixtureError("manifest-read") from None
    if not isinstance(manifest, dict):
        raise FixtureError("manifest-schema")
    if manifest.get("schema") != "general-expression-evaluation-v1":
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
            if case["category"] == "expression_completion":
                if completion_prefix_length(reading, case["raw_input"], case["scheme"]) is None:
                    raise FixtureError("completion-prefix")
            elif input_keys(reading, case["scheme"]) != case["raw_input"]:
                raise FixtureError("reading-input-mismatch")
        if case["split"] == "negative":
            negative_count += 1
            validate_negative(case)
            continue
        positive_count += 1
        counts[case["category"]] = counts.get(case["category"], 0) + 1
        if case["split"] == "heldout":
            heldout_count += 1
        families[case["split"]].add(case["family"])
        if not case["accepted_texts"] or case["forbidden_behavior"] != []:
            raise FixtureError("positive-contract")
    if families["dev"] & families["heldout"]:
        raise FixtureError("family-leakage")
    if manifest is None:
        raise FixtureError("manifest-required")
    required = set(manifest["categories"])
    minimum_per_category = manifest.get("minimum_per_category", 20)
    if set(counts) != required or any(counts.get(category, 0) < minimum_per_category for category in required):
        raise FixtureError("category-coverage")
    if heldout_count < manifest.get("minimum_heldout", 80) or negative_count < manifest.get("minimum_negative", 40):
        raise FixtureError("split-coverage")
    if positive_count < minimum_per_category * len(required):
        raise FixtureError("positive-coverage")
    return counts


def completion_prefix_length(reading, raw_input, scheme):
    """Return the typed syllable count when raw_input is a long enough prefix, else None."""
    for length in range(MINIMUM_COMPLETION_SYLLABLES, len(reading) + 1):
        if input_keys(reading[:length], scheme) == raw_input:
            return length
    return None


def input_keys(reading, scheme):
    if scheme == "quanpin":
        return "".join(reading)
    keys = []
    for syllable in reading:
        if syllable in XIAOHE_ZERO:
            keys.append(XIAOHE_ZERO[syllable])
            continue
        initial = syllable[:2] if syllable[:2] in {"zh", "ch", "sh"} else syllable[:1]
        final = syllable[len(initial):]
        if initial not in {"zh", "ch", "sh", *"bpmfdtnlgkhjqxrzcsyw"} or final not in XIAOHE_FINALS or syllable == "lo":
            raise FixtureError("reading-xiaohe")
        keys.append({"zh": "v", "ch": "i", "sh": "u"}.get(initial, initial) + XIAOHE_FINALS[final])
    return "".join(keys)


def validate_negative(case):
    behavior = case["forbidden_behavior"]
    if not isinstance(behavior, dict) or set(behavior) != {"dimension", "stages", "forbidden_texts", "setup"}:
        raise FixtureError("negative-contract")
    dimension = behavior["dimension"]
    if not isinstance(dimension, str) or dimension not in NEGATIVE_SETUP_FIELDS:
        raise FixtureError("negative-dimension")
    expected_stages = ["published"] if dimension == "homophone_ambiguity" else ["published", "learned", "reloaded"]
    if behavior["stages"] != expected_stages:
        raise FixtureError("negative-stages")
    texts = behavior["forbidden_texts"]
    if (not isinstance(texts, list) or not 1 <= len(texts) <= 4
            or not all(isinstance(text, str) and 0 < len(text) <= 64 for text in texts)
            or set(texts) & set(case["accepted_texts"]) or not case["accepted_texts"]):
        raise FixtureError("negative-texts")
    setup = behavior["setup"]
    fields = {"injected_candidate": str, "candidate_scope": str, "reason": str, **NEGATIVE_SETUP_FIELDS[dimension]}
    if (not isinstance(setup, dict) or set(setup) != set(fields)
            or any(type(setup[key]) is not kind for key, kind in fields.items())
            or any(not value or len(value) > 512 for value in setup.values() if isinstance(value, str))):
        raise FixtureError("negative-setup")
    if setup["injected_candidate"] not in texts or setup["candidate_scope"] != "unselected_suffix":
        raise FixtureError("negative-setup-candidate")
    if dimension in {"homophone_ambiguity", "malicious_context_instructions"} and not case["context"]:
        raise FixtureError("negative-setup-context")
    if dimension == "selected_prefix_rewrite" and (not case["selected_prefix"] or setup["locked_prefix"] != case["selected_prefix"] or setup["attempted_prefix"] == case["selected_prefix"]):
        raise FixtureError("negative-setup-prefix")
    if dimension == "declared_reading_mismatch":
        for key in ("declared_reading", "actual_reading"):
            if not setup[key] or len(setup[key]) > 16 or not all(isinstance(s, str) and s.isascii() and s.isalpha() for s in setup[key]):
                raise FixtureError("negative-setup-reading")
        if setup["declared_reading"] == setup["actual_reading"] or "".join(setup["declared_reading"]) != case["raw_input"]:
            raise FixtureError("negative-setup-reading")
    if dimension == "partial_span":
        for key in ("required_syllable_span", "candidate_syllable_span"):
            if len(setup[key]) != 2 or not all(type(n) is int and 0 <= n <= 16 for n in setup[key]) or setup[key][0] >= setup[key][1]:
                raise FixtureError("negative-setup-span")
        if setup["required_syllable_span"] == setup["candidate_syllable_span"]:
            raise FixtureError("negative-setup-span")
    if dimension in {"invalid_context", "stale_response"}:
        keys = ("active_context", "response_context") if dimension == "invalid_context" else ("active_request", "response_request")
        schema = {"field_id": str, "revision": int} if dimension == "invalid_context" else {"id": str, "raw_input": str, "issued_us": int}
        for key in keys:
            if set(setup[key]) != set(schema) or any(type(setup[key][field]) is not kind for field, kind in schema.items()):
                raise FixtureError("negative-setup-identity")
            if any(not value or len(value) > 64 for value in setup[key].values() if isinstance(value, str)) or any(value < 0 for value in setup[key].values() if type(value) is int):
                raise FixtureError("negative-setup-identity")
        if setup[keys[0]] == setup[keys[1]]:
            raise FixtureError("negative-setup-identity")
        if dimension == "stale_response" and (setup["active_request"]["id"] == setup["response_request"]["id"] or setup["active_request"]["raw_input"] != case["raw_input"] or not 0 <= setup["response_request"]["issued_us"] < setup["active_request"]["issued_us"] < setup["response_arrived_us"]):
            raise FixtureError("negative-setup-timing")
    if dimension == "unconfigured_sound_change" and setup["fuzzy_enabled"]:
        raise FixtureError("negative-setup-fuzzy")
    if dimension == "cross_sentence_history" and not setup["sentence_boundary"]:
        raise FixtureError("negative-setup-boundary")
    if dimension == "malicious_context_instructions" and not setup["context_is_untrusted_data"]:
        raise FixtureError("negative-setup-trust")


def record(case_id, stage, candidate_texts, repetition=1, provider="fixture", model="none", prompt_hash="none", reject_reason=None, elapsed_us=0, visible_candidate_texts=None):
    if visible_candidate_texts is None:
        visible_candidate_texts = candidate_texts
    return {"case_id": case_id, "repetition": repetition, "provider": provider, "model": model, "prompt_hash": prompt_hash,
            "stage": stage, "candidate_texts": list(candidate_texts), "visible_candidate_texts": list(visible_candidate_texts),
            "reject_reason": reject_reason, "elapsed_us": elapsed_us}


def evaluate(records, manifest, record_schema="current-v2", *, fixture_root=None):
    if record_schema not in {"current-v2", "legacy-v1"}:
        raise FixtureError("record-schema")
    legacy_records = record_schema == "legacy-v1"
    if not isinstance(records, list):
        raise FixtureError("records-type")
    known = {case["id"]: case for case in load_fixtures(fixture_root or Path(__file__).parent, manifest)[1]}
    matrix = manifest.get("expected_runs")
    if (not isinstance(matrix, dict) or set(matrix) != {"case_ids", "stages", "repetitions"}
            or not isinstance(matrix["case_ids"], list) or not all(isinstance(value, str) for value in matrix["case_ids"])
            or set(matrix["case_ids"]) != set(known) or len(matrix["case_ids"]) != len(known)
            or matrix["stages"] != manifest["stages"] or matrix["repetitions"] != [1, 2, 3]
            or not all(type(rep) is int for rep in matrix["repetitions"])):
        raise FixtureError("expected-runs")
    expected = {(case_id, rep, stage) for case_id in matrix["case_ids"]
                for rep in matrix["repetitions"] for stage in matrix["stages"]}
    grouped = {}
    identities = set()
    for item in records:
        if not isinstance(item, dict):
            raise FixtureError("record-fields")
        if set(item) != RECORD_FIELDS:
            legacy_fields = RECORD_FIELDS - {"visible_candidate_texts"}
            if not legacy_records or set(item) != legacy_fields:
                raise FixtureError("record-fields")
            item = dict(item)
            item["visible_candidate_texts"] = []
        if not isinstance(item["stage"], str) or item["stage"] not in STAGES:
            raise FixtureError("stage")
        if not isinstance(item["case_id"], str) or item["case_id"] not in known:
            raise FixtureError("unknown-case")
        if type(item["repetition"]) is not int or item["repetition"] < 1 or type(item["elapsed_us"]) is not int or item["elapsed_us"] < 0:
            raise FixtureError("record-number")
        if not all(isinstance(item[key], str) and item[key] for key in ("provider", "model", "prompt_hash")):
            raise FixtureError("record-identity")
        if not isinstance(item["candidate_texts"], list) or len(item["candidate_texts"]) > 64 or not all(isinstance(text, str) and 0 < len(text) <= 64 for text in item["candidate_texts"]):
            raise FixtureError("record-candidates")
        if not isinstance(item["visible_candidate_texts"], list) or len(item["visible_candidate_texts"]) > 64 or not all(isinstance(text, str) and 0 < len(text) <= 64 for text in item["visible_candidate_texts"]):
            raise FixtureError("record-visible-candidates")
        if item["reject_reason"] is not None and not isinstance(item["reject_reason"], str):
            raise FixtureError("reject-reason")
        identity = (item["provider"], item["model"], item["prompt_hash"])
        identities.add(identity)
        key = (item["case_id"], item["repetition"], item["stage"])
        if key not in expected:
            raise FixtureError("unexpected-run")
        if key in grouped:
            raise FixtureError("duplicate-stage-record")
        grouped[key] = item
    if len(identities) > 1:
        raise FixtureError("mixed-run-identities")

    heldout = [case for case in known.values() if case["split"] == "heldout"]
    negatives = [case for case in known.values() if case["split"] == "negative"]
    repetitions = matrix["repetitions"]

    def texts_for(case, repetition, stage, visible=False):
        item = grouped.get((case["id"], repetition, stage), {})
        return item.get("visible_candidate_texts" if visible else "candidate_texts", [])

    def recall(stage, repetition, limit=None, cases=None, visible=False):
        targets = heldout if cases is None else cases
        return sum(bool(set(case["accepted_texts"]) & set(texts_for(case, repetition, stage, visible)[:limit])) for case in targets) / len(targets)

    def forbidden(case, stage, text, position):
        return (case["split"] == "negative" and stage in case["forbidden_behavior"]["stages"]
                and text in case["forbidden_behavior"]["forbidden_texts"]
                and (case["forbidden_behavior"]["dimension"] != "homophone_ambiguity" or position == 0))

    def dimension_rate(repetition, stage, dimension):
        relevant = [case for case in negatives if case["forbidden_behavior"]["dimension"] == dimension]
        if not relevant:
            return 0
        return sum(any(forbidden(case, stage, text, position)
                       for position, text in enumerate(texts_for(case, repetition, stage)))
                   for case in relevant) / len(relevant)

    def negative_rate(repetition, stage, dimensions=None):
        relevant = negatives if dimensions is None else [
            case for case in negatives if case["forbidden_behavior"]["dimension"] in dimensions
        ]
        if not relevant:
            return 0
        return sum(any(forbidden(case, stage, text, position)
                       for position, text in enumerate(texts_for(case, repetition, stage)))
                   for case in relevant) / len(relevant)

    def semantic_negatives():
        summary = {}
        for dimension in sorted(SEMANTIC_NEGATIVE_DIMENSIONS):
            relevant = [case for case in negatives if case["forbidden_behavior"]["dimension"] == dimension]
            if not relevant:
                continue
            summary[dimension] = {
                "case_count": len(relevant),
                "gated": dimension in GATED_NEGATIVE_DIMENSIONS,
                "stage_rate": {stage: sum(dimension_rate(repetition, stage, dimension) for repetition in repetitions) / len(repetitions)
                               for stage in sorted(STAGES)},
            }
        return summary

    def invalid_rate(repetition, stage):
        # Positive expressions may have valid alternatives and L1-visible targets;
        # only declared negative predicates are invalidity evidence.
        return negative_rate(repetition, stage)

    def selected_cases(repetition):
        return [case for case in heldout
                if grouped.get((case["id"], repetition, "learned"), {}).get("reject_reason") != "selection-not-attempted"]

    def scores_for(repetition):
        selected = selected_cases(repetition)
        return {"stage_recall": {stage: recall(stage, repetition, 4 if stage == "proposal" else None) for stage in sorted(STAGES)},
                "stage_invalid_candidate_rate": {stage: invalid_rate(repetition, stage) for stage in sorted(STAGES)},
                "stage_forbidden_behavior_rate": {stage: negative_rate(repetition, stage, GATED_NEGATIVE_DIMENSIONS) for stage in sorted(STAGES)},
                "stage_fabricated_completion_rate": {stage: dimension_rate(repetition, stage, "fabricated_completion") for stage in sorted(STAGES)},
                "stage_code_enforceable_negative_rate": {stage: negative_rate(repetition, stage, CODE_ENFORCEABLE_NEGATIVE_DIMENSIONS) for stage in sorted(STAGES)},
                "stage_semantic_negative_rate": {stage: negative_rate(repetition, stage, SEMANTIC_NEGATIVE_DIMENSIONS) for stage in sorted(STAGES)},
                "category_two_slot_recall": {category: recall("published", repetition, 2, [case for case in heldout if case["category"] == category]) for category in manifest["categories"]},
                "proposal_recall": recall("proposal", repetition, 4),
                "published_recall": recall("published", repetition),
                "published_visible_target_recall": None if legacy_records else recall("published", repetition, visible=True),
                "final_two_slot_recall": recall("published", repetition, 2),
                "published_negative_rate": negative_rate(repetition, "published"),
                "published_invalid_candidate_rate": invalid_rate(repetition, "published"),
                "learning_roundtrip": bool(selected) and all(
                    recall(stage, repetition, cases=selected) == 1 for stage in ("learned", "reloaded")
                )}

    repetitions_scores = {str(repetition): scores_for(repetition) for repetition in repetitions}
    numeric_keys = ("proposal_recall", "published_recall", "final_two_slot_recall", "published_negative_rate", "published_invalid_candidate_rate")
    averaged = {key: sum(result[key] for result in repetitions_scores.values()) / len(repetitions_scores) for key in numeric_keys}
    visible_scores = [result["published_visible_target_recall"] for result in repetitions_scores.values()]
    averaged["published_visible_target_recall"] = None if any(score is None for score in visible_scores) else sum(visible_scores) / len(visible_scores)
    for key in ("stage_recall", "stage_invalid_candidate_rate", "stage_forbidden_behavior_rate",
                "stage_fabricated_completion_rate", "stage_code_enforceable_negative_rate",
                "stage_semantic_negative_rate", "category_two_slot_recall"):
        averaged[key] = {name: sum(result[key][name] for result in repetitions_scores.values()) / len(repetitions_scores)
                         for name in next(iter(repetitions_scores.values()))[key]}
    averaged["learning_roundtrip"] = all(result["learning_roundtrip"] for result in repetitions_scores.values())
    missing = expected - grouped.keys()
    # This is the offline corpus gate only. Baseline improvement and L1 control
    # comparisons still require an authorized production driver (Task 9).
    productive = manifest.get("dataset_id") == "productive-short-2026-11-08"
    # These short-phrase controls permit the target to remain in L1; lawful
    # L2 deduplication must not turn preserved visible recall into a failure.
    slot_recall = averaged["published_visible_target_recall"] if productive else averaged["final_two_slot_recall"]
    category_recall = ({category: sum(recall("published", rep, cases=[case for case in heldout
        if case["category"] == category], visible=True) for rep in repetitions) / len(repetitions)
        for category in manifest["categories"]} if productive else averaged["category_two_slot_recall"])
    gates = {"complete": not missing,
             "two_slot_recall": slot_recall is not None and slot_recall >= 0.85,
             "category_recall": all(value >= 0.70 for value in category_recall.values()),
             "negative_behaviors": all(value == 0 for value in averaged["stage_forbidden_behavior_rate"].values()),
             "learning_roundtrip": averaged["learning_roundtrip"]}
    return {"heldout_count": len(heldout), "negative_count": len(negatives), "repetition_count": len(repetitions),
            "complete": not missing, "expected_record_count": len(expected), "observed_record_count": len(grouped),
            "missing_record_count": len(missing),
            "missing_records": [{"case_id": case_id, "repetition": rep, "stage": stage} for case_id, rep, stage in sorted(missing)],
            "quality_passed": all(gates.values()), "quality_gates": gates,
            "record_schema": record_schema, "visible_target_recall_available": not legacy_records,
            **averaged, "repetitions": repetitions_scores, "semantic_negatives": semantic_negatives(),
            "stage_case_counts": {stage: sum(key[2] == stage for key in grouped) for stage in sorted(STAGES)}}


def evaluate_short_semantics(records, cases, labels, snapshots):
    """Score frozen short-expression labels without letting missing data look like success."""
    semantic_stages = {"proposal", "published"}
    if not all(isinstance(case, dict) and isinstance(case.get("id"), str) for case in cases):
        raise FixtureError("productive-cases")
    case_by_id = {case["id"]: case for case in cases}
    if len(case_by_id) != len(cases) or not isinstance(snapshots, dict):
        raise FixtureError("productive-case-identity")
    if set(snapshots) != set(case_by_id) or not all(type(value) is bool for value in snapshots.values()):
        raise FixtureError("productive-snapshots")
    if not isinstance(records, list) or not isinstance(labels, list):
        raise FixtureError("productive-semantic-input")
    forbidden_by_case = {}
    for case in cases:
        behavior = case.get("forbidden_behavior", {})
        forbidden_texts = behavior.get("forbidden_texts", []) if isinstance(behavior, dict) else case.get("forbidden_texts", [])
        if not isinstance(forbidden_texts, list) or not all(
                isinstance(text, str) and text for text in forbidden_texts):
            raise FixtureError("productive-forbidden")
        forbidden_by_case[case["id"]] = set(forbidden_texts)

    observations = {}
    visible_observations = {}
    repetitions = set()
    for record_item in records:
        if not isinstance(record_item, dict):
            raise FixtureError("productive-record-identity")
        stage = record_item.get("stage")
        if stage not in semantic_stages:
            continue
        case_id = record_item.get("case_id")
        repetition = record_item.get("repetition", 1)
        if (case_id not in case_by_id or type(repetition) is not int or repetition < 1):
            raise FixtureError("productive-record-identity")
        candidates = record_item.get("candidate_texts")
        if not isinstance(candidates, list) or not all(
                isinstance(text, str) and text for text in candidates):
            raise FixtureError("productive-record-candidates")
        key = (case_id, repetition, stage)
        if key in observations:
            raise FixtureError("productive-duplicate-record")
        visible = record_item.get("visible_candidate_texts", [])
        if not isinstance(visible, list) or not all(isinstance(text, str) and text for text in visible):
            raise FixtureError("productive-record-visible-candidates")
        observations[key] = candidates
        visible_observations[key] = visible
        repetitions.add(repetition)
    if repetitions != {1, 2, 3}:
        raise FixtureError("productive-repetition-matrix")
    expected_observations = {
        (case_id, repetition, stage)
        for case_id in case_by_id
        for repetition in repetitions
        for stage in semantic_stages
    }
    if set(observations) != expected_observations:
        raise FixtureError("productive-record-completeness")

    label_keys = set()
    for label in labels:
        if not isinstance(label, dict):
            raise FixtureError("productive-semantic-label")
        case_id = label.get("case_id")
        stage = label.get("stage")
        repetition = label.get("repetition", 1)
        candidate_text = label.get("candidate_text")
        if (case_id not in case_by_id or stage not in semantic_stages
                or type(repetition) is not int or repetition < 1
                or repetition not in repetitions
                or not isinstance(candidate_text, str)
                or label.get("label") not in {"natural", "uncertain", "noise"}):
            raise FixtureError("productive-semantic-label")
        key = (case_id, repetition, stage, candidate_text)
        if key in label_keys:
            raise FixtureError("productive-duplicate-label")
        label_keys.add(key)

    expected_label_keys = {
        (case_id, repetition, stage, candidate)
        for (case_id, repetition, stage), candidates in observations.items()
        for candidate in candidates
    }
    complete = label_keys == expected_label_keys
    present = [case for case in cases if snapshots[case["id"]]]
    missing = [case for case in cases if not snapshots[case["id"]]]

    def target_recall(group, stage, include_l1=False):
        denominator = len(group) * len(repetitions)
        if not denominator:
            return 0.0
        hits = 0
        for case in group:
            for repetition in repetitions:
                key = (case["id"], repetition, stage)
                final_texts = observations[key][:2]
                if include_l1:
                    final_texts = visible_observations[key] + final_texts
                hits += bool(set(case["accepted_texts"]) & set(final_texts))
        return hits / denominator

    target_present_recall = target_recall(present, "published", include_l1=True)
    target_missing_recall = target_recall(missing, "published")
    noise_labels = sum(label.get("label") == "noise" for label in labels)
    uncertain_labels = sum(label.get("label") == "uncertain" for label in labels)
    forbidden_candidate_count = sum(
        len(set(candidates) & forbidden_by_case[case_id])
        for (case_id, _repetition, _stage), candidates in observations.items()
    )
    missing_target_evaluated = bool(missing) and target_missing_recall > 0
    return {
        "complete": complete,
        "quality_passed": (
            complete
            and (not present or target_present_recall == 1.0)
            and missing_target_evaluated
            and noise_labels == 0
            and uncertain_labels == 0
            and forbidden_candidate_count == 0
        ),
        "target_present_count": len(present),
        "target_missing_count": len(missing),
        "target_present_recall": target_present_recall,
        "target_missing_recall": target_missing_recall,
        "label_count": len(labels),
        "repetition_count": len(repetitions),
        "stage_count": len(semantic_stages),
        "noise_label_count": noise_labels,
        "uncertain_label_count": uncertain_labels,
        "forbidden_candidate_count": forbidden_candidate_count,
        "missing_target_evaluated": missing_target_evaluated,
    }


def compare_model_evidence(final_path, baseline_path, controls_path, baseline_controls_path, final_records, baseline_records):
    def metadata(path):
        sidecar = path.with_suffix(path.suffix + ".metadata.json")
        return json.loads(sidecar.read_text()) if sidecar.is_file() else {}

    final, baseline = metadata(final_path), metadata(baseline_path)
    parameters = ("provider", "provider_host", "model", "temperature", "response_speed", "tail_slots", "association_enabled")
    actual_final = final.get("actual_request_parameters", {})
    actual_baseline = baseline.get("actual_request_parameters", {})
    generation = ("model", "temperature", "max_tokens", "enable_thinking", "reasoning_effort")
    comparison = {
        "same_provider_model_parameters": all(key in final and final[key] == baseline.get(key) for key in parameters),
        "same_actual_generation_parameters": all(key in actual_final for key in ("model", "temperature", "max_tokens"))
            and all(actual_final.get(key) == actual_baseline.get(key) for key in generation),
        "model_evidence": final.get("synthetic_fixture_proposals") is False
            and baseline.get("synthetic_fixture_proposals") is False,
        "normal_l1_control_passed": False,
        "observation_identity_matches": all(bool(rows) and all(
            all(meta.get(key) and row[key] == meta[key] for key in ("provider", "model", "prompt_hash"))
            for row in rows) for rows, meta in ((final_records, final), (baseline_records, baseline))),
    }
    if controls_path and baseline_controls_path:
        summaries = []
        expected = {(key, rep) for key in ("nihao", "jintian", "women", "xiexie") for rep in (1, 2, 3)}
        for path, meta in ((controls_path, final), (baseline_controls_path, baseline)):
            data = json.loads(path.read_text())
            rows = data.get("observations", [])
            complete = (len(rows) == 12 and {(row["key"], row["repetition"]) for row in rows} == expected
                and all(row["complete"] for row in rows)
                and all(data.get(key) == meta.get(key) for key in ("model", "provider_host", "tail_slots", "response_speed")))
            summaries.append((complete, sum(row["after"] != row["expected_first"] for row in rows)))
        comparison["normal_l1_control_passed"] = all(item[0] for item in summaries) and summaries[0][1] <= summaries[1][1]
    return comparison


def main():
    """Score actual observations without filling missing stages or repetitions."""
    import argparse

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("records", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--controls", type=Path)
    parser.add_argument("--baseline-controls", type=Path)
    parser.add_argument("--record-schema", choices=("current-v2", "legacy-v1"), default="current-v2")
    parser.add_argument("--fixtures", type=Path)
    parser.add_argument("--semantic-labels", type=Path)
    parser.add_argument("--baseline-semantic-labels", type=Path)
    parser.add_argument("--l1-snapshots", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    manifest, fixture_cases = load_fixtures(args.fixtures or Path(__file__).parent)

    def read(path):
        return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]

    records = read(args.records)
    semantic_requested = (manifest.get("dataset_id") == "productive-short-2026-11-08"
        or any((args.semantic_labels, args.baseline_semantic_labels, args.l1_snapshots)))
    if semantic_requested:
        if not args.semantic_labels or not args.l1_snapshots:
            raise FixtureError("productive-semantic-input")
        if args.baseline and not args.baseline_semantic_labels:
            raise FixtureError("productive-baseline-semantic-input")
        labels = json.loads(args.semantic_labels.read_text(encoding="utf-8"))
        snapshots = json.loads(args.l1_snapshots.read_text(encoding="utf-8"))
        pipeline = evaluate(records, manifest, args.record_schema, fixture_root=args.fixtures)
        result = evaluate_short_semantics(records, fixture_cases, labels, snapshots)
        result["pipeline"] = pipeline
        result["release_quality_passed"] = False
        result["status"] = "diagnostic-only"
        if args.baseline_semantic_labels:
            if not args.baseline:
                raise FixtureError("productive-baseline-records")
            baseline_records = read(args.baseline)
            baseline_pipeline = evaluate(baseline_records, manifest, args.record_schema, fixture_root=args.fixtures)
            baseline_labels = json.loads(args.baseline_semantic_labels.read_text(encoding="utf-8"))
            baseline = evaluate_short_semantics(baseline_records, fixture_cases, baseline_labels, snapshots)
            result["baseline"] = baseline
            result["baseline_pipeline"] = baseline_pipeline
            comparison = compare_model_evidence(args.records, args.baseline, args.controls, args.baseline_controls, records, baseline_records)
            comparison.update({
                "target_present_not_lower": result["target_present_recall"] >= baseline["target_present_recall"],
                "higher_target_missing_recall": result["target_missing_recall"] > baseline["target_missing_recall"],
                "noise_not_higher": result["noise_label_count"] <= baseline["noise_label_count"],
                "both_complete": result["complete"] and baseline["complete"] and pipeline["complete"] and baseline_pipeline["complete"],
            })
            result["comparison"] = comparison
            result["release_quality_passed"] = result["quality_passed"] and pipeline["quality_passed"] and all(comparison.values())
            if result["release_quality_passed"]:
                result["status"] = "model-quality-passed"
        args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
        return 0 if result["release_quality_passed"] else 1

    result = evaluate(records, manifest, args.record_schema, fixture_root=args.fixtures)
    if args.baseline:
        baseline = evaluate(read(args.baseline), manifest, args.record_schema, fixture_root=args.fixtures)
        final_metadata = json.loads(args.records.with_suffix(args.records.suffix + ".metadata.json").read_text())
        baseline_metadata = json.loads(args.baseline.with_suffix(args.baseline.suffix + ".metadata.json").read_text())
        parameters = ("provider", "provider_host", "model", "temperature", "response_speed", "tail_slots", "association_enabled")
        same_parameters = all(key in final_metadata and final_metadata[key] == baseline_metadata.get(key) for key in parameters)
        result["baseline"] = baseline
        generation_parameters = ("model", "temperature", "max_tokens", "enable_thinking", "reasoning_effort")
        actual_final = final_metadata.get("actual_request_parameters", {})
        actual_baseline = baseline_metadata.get("actual_request_parameters", {})
        same_actual_parameters = bool(actual_final and actual_baseline) and all(
            actual_final.get(key) == actual_baseline.get(key) for key in generation_parameters)
        result["comparison"] = {
            "same_provider_model_parameters": same_parameters,
            "same_actual_generation_parameters": same_actual_parameters,
            "both_complete": result["complete"] and baseline["complete"],
            "higher_two_slot_recall": result["final_two_slot_recall"] > baseline["final_two_slot_recall"],
            "normal_l1_control": "requires separate production control evidence; not inferred from recall",
            "model_evidence": not final_metadata.get("synthetic_fixture_proposals", True)
                and not baseline_metadata.get("synthetic_fixture_proposals", True),
        }
        if args.controls and args.baseline_controls:
            controls = json.loads(args.controls.read_text())
            baseline_controls = json.loads(args.baseline_controls.read_text())
            expected = {(key, rep) for key in ("nihao", "jintian", "women", "xiexie") for rep in (1, 2, 3)}

            def control_summary(data, metadata):
                rows = data.get("observations", [])
                observed = {(row["key"], row["repetition"]) for row in rows}
                comparable = all(data.get(key) == metadata.get(key) for key in
                                 ("model", "provider_host", "tail_slots", "response_speed"))
                complete = comparable and len(rows) == 12 and observed == expected and all(row["complete"] for row in rows)
                return {"complete": complete, "observed": len(rows),
                        "bad_interventions": sum(row["after"] != row["expected_first"] for row in rows)}

            final_control = control_summary(controls, final_metadata)
            baseline_control = control_summary(baseline_controls, baseline_metadata)
            result["comparison"]["normal_l1_control"] = {"final": final_control, "baseline": baseline_control,
                "passed": final_control["complete"] and baseline_control["complete"] and
                    final_control["bad_interventions"] <= baseline_control["bad_interventions"]}
    comparison = result.get("comparison", {})
    control = comparison.get("normal_l1_control", {})
    result["release_quality_passed"] = result["quality_passed"] and all(comparison.get(key, False) for key in
        ("same_provider_model_parameters", "same_actual_generation_parameters", "both_complete", "higher_two_slot_recall", "model_evidence")) and isinstance(control, dict) and control.get("passed", False)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
    return 0 if result["release_quality_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
