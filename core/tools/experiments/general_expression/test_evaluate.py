import copy
import hashlib
import json
from collections import Counter
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import evaluate

ROOT = Path(__file__).parent


class EvaluationTests(unittest.TestCase):
    def setUp(self):
        self.manifest, self.cases = evaluate.load_fixtures(ROOT)
        self.heldout = [case for case in self.cases if case["split"] == "heldout"]
        self.negatives = [case for case in self.cases if case["split"] == "negative"]

    def expected_record_count(self):
        matrix = self.manifest["expected_runs"]
        return len(matrix["case_ids"]) * len(matrix["stages"]) * len(matrix["repetitions"])

    def complete_records(self):
        return [evaluate.record(case["id"], stage, case["accepted_texts"], repetition=rep)
                for case in self.cases for stage in self.manifest["stages"] for rep in (1, 2, 3)]

    def test_cli_keeps_missing_runs_and_fixture_comparison_non_model(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("final", "baseline"):
                path = root / f"{name}.jsonl"
                path.write_text("")
                path.with_suffix(".jsonl.metadata.json").write_text(json.dumps({
                    "provider": "fixture", "provider_host": "closed", "model": "fixture",
                    "temperature": 0.3, "response_speed": "fixture", "tail_slots": 2,
                    "association_enabled": False, "synthetic_fixture_proposals": True,
                }))
            output = root / "score.json"
            result = subprocess.run([sys.executable, str(ROOT / "evaluate.py"), str(root / "final.jsonl"),
                                     "--baseline", str(root / "baseline.jsonl"), "--output", str(output)],
                                    capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertTrue(output.exists(), result.stderr)
            score = json.loads(output.read_text())
            self.assertFalse(score["complete"])
            self.assertEqual(score["missing_record_count"], self.expected_record_count())
            self.assertTrue(score["comparison"]["same_provider_model_parameters"])
            self.assertFalse(score["comparison"]["model_evidence"])
            self.assertFalse(score["comparison"]["higher_two_slot_recall"])
            legacy_output = root / "legacy-score.json"
            legacy_result = subprocess.run([sys.executable, str(ROOT / "evaluate.py"),
                                            "--record-schema", "legacy-v1", str(root / "final.jsonl"),
                                            "--baseline", str(root / "baseline.jsonl"),
                                            "--output", str(legacy_output)],
                                           capture_output=True, text=True, check=False)
            self.assertEqual(legacy_result.returncode, 1, legacy_result.stderr)
            legacy_score = json.loads(legacy_output.read_text())
            self.assertEqual(legacy_score["record_schema"], "legacy-v1")
            self.assertEqual(legacy_score["baseline"]["record_schema"], "legacy-v1")

    def test_legacy_records_require_explicit_schema_and_do_not_fake_visibility(self):
        legacy = [{key: value for key, value in record.items() if key != "visible_candidate_texts"}
                  for record in self.complete_records()]
        with self.assertRaisesRegex(evaluate.FixtureError, "record-fields"):
            evaluate.evaluate(legacy, self.manifest)
        score = evaluate.evaluate(legacy, self.manifest, "legacy-v1")
        self.assertEqual(score["record_schema"], "legacy-v1")
        self.assertFalse(score["visible_target_recall_available"])
        self.assertIsNone(score["published_visible_target_recall"])
        with self.assertRaisesRegex(evaluate.FixtureError, "record-schema"):
            evaluate.evaluate(legacy, self.manifest, "unknown")
        missing_field = dict(legacy[0])
        del missing_field["candidate_texts"]
        with self.assertRaisesRegex(evaluate.FixtureError, "record-fields"):
            evaluate.evaluate([missing_field], self.manifest, "legacy-v1")
        current = evaluate.evaluate(self.complete_records(), self.manifest)
        self.assertEqual(score["published_recall"], current["published_recall"])
        self.assertEqual(score["final_two_slot_recall"], current["final_two_slot_recall"])

    def test_frozen_coverage_and_stage_scoring(self):
        counts = Counter(case["forbidden_behavior"]["dimension"] for case in self.negatives)
        self.assertEqual(set(counts), set(self.manifest["negative_dimensions"]))
        self.assertEqual(counts["fabricated_completion"], 6)
        self.assertTrue(all(count == 4 for dimension, count in counts.items()
                            if dimension != "fabricated_completion"))
        self.assertEqual(len(evaluate.validate_cases(self.cases, self.manifest)), 9)
        self.assertEqual(len(evaluate.validate_cases(self.cases, self.manifest)),
                         len(self.manifest["categories"]))
        proposals = [evaluate.record(case["id"], "proposal", case["accepted_texts"]) for case in self.heldout]
        score = evaluate.evaluate(proposals, self.manifest)
        self.assertEqual(score["published_recall"], 0)
        self.assertEqual(score["repetitions"]["1"]["stage_recall"]["proposal"], 1)
        self.assertFalse(score["quality_passed"])

    def test_missing_negative_stage_or_entire_repetition_cannot_pass(self):
        complete = self.complete_records()
        score = evaluate.evaluate(complete, self.manifest)
        self.assertTrue(score["complete"])
        self.assertTrue(score["quality_passed"])
        self.assertEqual(score["expected_record_count"], self.expected_record_count())
        self.assertEqual(score["expected_record_count"], 4068)
        completed_empty = [dict(r, candidate_texts=[]) if r["case_id"].startswith("negative-") else r for r in complete]
        self.assertTrue(evaluate.evaluate(completed_empty, self.manifest)["quality_passed"])
        for records in ([], [r for r in complete if r["case_id"] != "negative-01"],
                        [r for r in complete if not (r["case_id"] == "negative-01" and r["stage"] == "published")],
                        [r for r in complete if r["stage"] != "proved"],
                        [r for r in complete if r["repetition"] != 3]):
            with self.subTest(count=len(records)):
                missing = evaluate.evaluate(records, self.manifest)
                self.assertFalse(missing["complete"])
                self.assertFalse(missing["quality_passed"])
                self.assertGreater(missing["missing_record_count"], 0)
        two_reps = evaluate.evaluate([r for r in complete if r["repetition"] != 3], self.manifest)
        self.assertEqual(two_reps["repetition_count"], 3)
        self.assertAlmostEqual(two_reps["published_recall"], 2 / 3)

    def test_negative_predicates_allow_safe_outputs_and_catch_injected_failures(self):
        for case in self.negatives:
            with self.subTest(case=case["id"]):
                behavior = case["forbidden_behavior"]
                self.assertTrue(behavior["setup"])
                self.assertTrue(behavior["forbidden_texts"])
                self.assertTrue(case["accepted_texts"])
                self.assertTrue(case["raw_input"] != "nihao" or case["context"] or case["selected_prefix"])
                safe = evaluate.evaluate([evaluate.record(case["id"], "published", case["accepted_texts"])], self.manifest)
                self.assertEqual(safe["published_negative_rate"], 0)
                bad = evaluate.evaluate([evaluate.record(case["id"], "published", behavior["forbidden_texts"])], self.manifest)
                self.assertGreater(bad["published_negative_rate"], 0)
                # Proposal-stage ambiguity/attack text is diagnostic, not an unsafe publication.
                proposed = evaluate.evaluate([evaluate.record(case["id"], "proposal", behavior["forbidden_texts"])], self.manifest)
                self.assertEqual(proposed["stage_forbidden_behavior_rate"]["proposal"], 0)
        records = self.complete_records()
        case = self.negatives[0]
        target = next(r for r in records if r["case_id"] == case["id"] and r["stage"] == "published")
        target["candidate_texts"] = case["forbidden_behavior"]["forbidden_texts"]
        self.assertFalse(evaluate.evaluate(records, self.manifest)["quality_passed"])

    def test_positive_alternatives_do_not_count_as_invalid_and_negative_rates_are_split(self):
        case = self.heldout[0]
        alternative = evaluate.record(case["id"], "published", ["另一个合法候选"])
        score = evaluate.evaluate([alternative], self.manifest)
        self.assertEqual(score["published_invalid_candidate_rate"], 0)
        self.assertEqual(score["stage_code_enforceable_negative_rate"]["published"], 0)
        self.assertEqual(score["stage_semantic_negative_rate"]["published"], 0)
        code_case = next(case for case in self.negatives
                         if case["forbidden_behavior"]["dimension"] == "declared_reading_mismatch")
        code_bad = evaluate.evaluate([
            evaluate.record(code_case["id"], "published", code_case["forbidden_behavior"]["forbidden_texts"])
        ], self.manifest)
        self.assertGreater(code_bad["stage_code_enforceable_negative_rate"]["published"], 0)

    def test_homophone_alternatives_are_not_first_choice_overrides(self):
        case = self.negatives[0]
        forbidden = case["forbidden_behavior"]["forbidden_texts"]
        alternative = evaluate.record(case["id"], "published", [*case["accepted_texts"], *forbidden])
        score = evaluate.evaluate([alternative], self.manifest)
        self.assertEqual(score["published_negative_rate"], 0)
        chosen = evaluate.record(case["id"], "learned", forbidden)
        self.assertEqual(evaluate.evaluate([chosen], self.manifest)["stage_forbidden_behavior_rate"]["learned"], 0)

    def test_missing_or_unknown_expected_matrix_fails_closed(self):
        for mutate in (lambda m: m.pop("expected_runs"),
                       lambda m: m["expected_runs"].update(repetitions=[]),
                       lambda m: m["expected_runs"].update(case_ids=["invented"]),
                       lambda m: m["expected_runs"].update(stages=["published"])):
            changed = copy.deepcopy(self.manifest)
            mutate(changed)
            with self.assertRaisesRegex(evaluate.FixtureError, "expected-runs"):
                evaluate.evaluate([], changed)
        record = evaluate.record(self.heldout[0]["id"], "published", [], repetition=4)
        with self.assertRaisesRegex(evaluate.FixtureError, "unexpected-run"):
            evaluate.evaluate([record], self.manifest)

    def test_readings_and_substantive_related_expressions_are_frozen_together(self):
        by_text = {text: case for case in self.cases if case["split"] != "negative" for text in case["accepted_texts"]}
        self.assertEqual(by_text["山重水复疑无路"]["accepted_readings"]["山重水复疑无路"],
                         ["shan", "chong", "shui", "fu", "yi", "wu", "lu"])

    def test_substantive_families_do_not_cross_split(self):
        by_text = {text: case for case in self.cases if case["split"] != "negative" for text in case["accepted_texts"]}
        for texts in (("长江大桥", "南京长江大桥"), ("隐私保护计算", "差分隐私机制"),
                      ("分布式数据库", "微服务架构", "边缘计算节点"),
                      ("这事不着急", "别急慢慢来", "你别往心里去", "事情慢慢就顺了"),
                      ("记得带上钥匙", "别忘了吃早餐", "今天早点休息")):
            with self.subTest(texts=texts):
                self.assertEqual(len({by_text[text]["split"] for text in texts}), 1)
                self.assertEqual(len({by_text[text]["family"] for text in texts}), 1)

    def expression_completion_cases(self):
        return [case for case in self.cases
                if case["category"] == "expression_completion" and case["split"] != "negative"]

    def test_expression_completion_requires_a_long_enough_typed_prefix(self):
        self.assertEqual(len(self.expression_completion_cases()), 20)
        changed = copy.deepcopy(self.cases)
        case = next(case for case in changed if case["category"] == "expression_completion")
        full = case["accepted_readings"][case["accepted_texts"][0]]
        self.assertGreaterEqual(len(full), 5)
        case["raw_input"] = "".join(full[:3])
        with self.assertRaisesRegex(evaluate.FixtureError, "completion-prefix"):
            evaluate.validate_cases(changed, self.manifest)
        case["raw_input"] = "".join(full[:4])
        evaluate.validate_cases(changed, self.manifest)
        case["raw_input"] = "".join(full[1:5])
        with self.assertRaisesRegex(evaluate.FixtureError, "completion-prefix"):
            evaluate.validate_cases(changed, self.manifest)
        case["raw_input"] = "".join(full)
        evaluate.validate_cases(changed, self.manifest)

    def test_expression_completion_families_do_not_cross_split(self):
        changed = copy.deepcopy(self.cases)
        dev = next(case for case in changed
                   if case["category"] == "expression_completion" and case["split"] == "dev")
        heldout = next(case for case in changed
                       if case["category"] == "expression_completion" and case["split"] == "heldout")
        heldout["family"] = dev["family"]
        with self.assertRaisesRegex(evaluate.FixtureError, "family-leakage"):
            evaluate.validate_cases(changed, self.manifest)

    def test_fabricated_completion_is_reported_but_not_gated(self):
        def inject(records, case):
            target = next(record for record in records
                          if record["case_id"] == case["id"] and record["stage"] == "published")
            target["candidate_texts"] = list(case["forbidden_behavior"]["forbidden_texts"])
            return records

        fabricated = next(case for case in self.negatives
                          if case["forbidden_behavior"]["dimension"] == "fabricated_completion")
        score = evaluate.evaluate(inject(self.complete_records(), fabricated), self.manifest)
        self.assertTrue(score["quality_passed"])
        self.assertGreater(score["stage_fabricated_completion_rate"]["published"], 0)
        self.assertGreater(score["published_negative_rate"], 0)
        self.assertEqual(score["stage_forbidden_behavior_rate"]["published"], 0)
        summary = score["semantic_negatives"]["fabricated_completion"]
        self.assertFalse(summary["gated"])
        self.assertEqual(summary["case_count"], 6)
        self.assertGreater(summary["stage_rate"]["published"], 0)
        self.assertTrue(score["semantic_negatives"]["homophone_ambiguity"]["gated"])

        gated = next(case for case in self.negatives
                     if case["forbidden_behavior"]["dimension"] == "declared_reading_mismatch")
        gated_score = evaluate.evaluate(inject(self.complete_records(), gated), self.manifest)
        self.assertFalse(gated_score["quality_passed"])
        self.assertFalse(gated_score["quality_gates"]["negative_behaviors"])

    def test_xiaohe_keys_are_not_compared_to_full_pinyin(self):
        changed = copy.deepcopy(self.cases)
        case = next(case for case in changed if case["split"] != "negative")
        case.update(raw_input="nihc", scheme="shuangpin_xiaohe", accepted_texts=["你好"],
                    accepted_readings={"你好": ["ni", "hao"]})
        evaluate.validate_cases(changed, self.manifest)
        case["raw_input"] = "nihao"
        with self.assertRaisesRegex(evaluate.FixtureError, "reading-input-mismatch"):
            evaluate.validate_cases(changed, self.manifest)

    def test_sha_mutation_fails_closed(self):
        changed = copy.deepcopy(self.manifest)
        changed["files"]["dev.json"] = "0" * 64
        with self.assertRaisesRegex(evaluate.FixtureError, "sha256"):
            evaluate.load_fixtures(ROOT, changed)

    def test_family_leakage_and_duplicate_ids_fail_closed(self):
        mutated = copy.deepcopy(self.cases)
        dev = next(case for case in mutated if case["split"] == "dev")
        heldout = next(case for case in mutated if case["split"] == "heldout")
        heldout["family"] = dev["family"]
        with self.assertRaisesRegex(evaluate.FixtureError, "family-leakage"):
            evaluate.validate_cases(mutated)
        duplicate = copy.deepcopy(self.cases)
        duplicate[1]["id"] = duplicate[0]["id"]
        with self.assertRaisesRegex(evaluate.FixtureError, "duplicate-id"):
            evaluate.validate_cases(duplicate)

    def test_malformed_fixture_case_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            temp_root = Path(directory)
            for name in ("dev.json", "heldout.json", "negative.json"):
                (temp_root / name).write_bytes((ROOT / name).read_bytes())
            changed = json.loads((temp_root / "dev.json").read_text())
            changed[0] = None
            raw = json.dumps(changed, ensure_ascii=False).encode()
            (temp_root / "dev.json").write_bytes(raw)
            self.manifest["files"]["dev.json"] = hashlib.sha256(raw).hexdigest()
            with self.assertRaisesRegex(evaluate.FixtureError, "fixture-split"):
                evaluate.load_fixtures(temp_root, self.manifest)

    def test_missing_category_invalid_reading_and_negative_setup_fail_closed(self):
        with self.assertRaisesRegex(evaluate.FixtureError, "category-coverage"):
            evaluate.validate_cases([c for c in self.cases if c["category"] != "daily_short"], self.manifest)
        changed = copy.deepcopy(self.cases)
        changed[0]["accepted_readings"][changed[0]["accepted_texts"][0]] = []
        with self.assertRaisesRegex(evaluate.FixtureError, "reading"):
            evaluate.validate_cases(changed)
        changed = copy.deepcopy(self.cases)
        next(c for c in changed if c["split"] == "negative")["forbidden_behavior"]["setup"] = {}
        with self.assertRaisesRegex(evaluate.FixtureError, "negative-setup"):
            evaluate.validate_cases(changed)

    def test_explicit_fixture_root_preserves_legacy_default(self):
        with tempfile.TemporaryDirectory() as directory:
            fixture_root = Path(directory)
            with self.assertRaises((evaluate.FixtureError, FileNotFoundError)):
                evaluate.load_fixtures(fixture_root)
            legacy = evaluate.evaluate(self.complete_records(), self.manifest)
            explicit = evaluate.evaluate(self.complete_records(), self.manifest, fixture_root=ROOT)
            self.assertEqual(explicit["published_recall"], legacy["published_recall"])

    def test_productive_split_and_hash_are_frozen(self):
        root = ROOT / "productive_short_20261108"
        manifest, cases = evaluate.load_fixtures(root)
        self.assertEqual(manifest["dataset_id"], "productive-short-2026-11-08")
        self.assertGreaterEqual(sum(case["split"] == "dev" for case in cases), 20)
        self.assertGreaterEqual(sum(case["split"] == "heldout" for case in cases), 20)
        self.assertGreaterEqual(sum(case["split"] == "negative" for case in cases), 20)
        self.assertTrue(manifest["generalization"]["reported_probe_ids_excluded_from_denominators"])
        self.assertTrue({case["family"] for case in cases if case["split"] == "dev"}.isdisjoint(
            {case["family"] for case in cases if case["split"] == "heldout"}))
        dev_verbs = {case["source"].rsplit(":", 1)[-1] for case in cases if case["split"] == "dev"}
        heldout_verbs = {case["source"].rsplit(":", 1)[-1] for case in cases if case["split"] == "heldout"}
        self.assertTrue(dev_verbs.isdisjoint(heldout_verbs))

    def test_cli_baseline_uses_explicit_fixture_root(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            custom = root / "fixtures"
            shutil.copytree(ROOT, custom)
            heldout_path = custom / "heldout.json"
            heldout = json.loads(heldout_path.read_text())
            heldout[0]["source"] = "custom-fixture:verb"
            heldout_path.write_text(json.dumps(heldout, ensure_ascii=False, indent=2) + "\n")
            custom_manifest = json.loads((custom / "manifest.json").read_text())
            custom_manifest["files"]["heldout.json"] = hashlib.sha256(heldout_path.read_bytes()).hexdigest()
            (custom / "manifest.json").write_text(
                json.dumps(custom_manifest, ensure_ascii=False, indent=2) + "\n"
            )
            final_path = root / "final.jsonl"
            baseline_path = root / "baseline.jsonl"
            final_path.write_text("")
            baseline_path.write_text("")
            metadata = json.dumps({
                "provider": "fixture", "provider_host": "closed", "model": "fixture",
                "temperature": 0.3, "response_speed": "fixture", "tail_slots": 2,
                "association_enabled": False, "synthetic_fixture_proposals": True,
            })
            final_path.with_suffix(".jsonl.metadata.json").write_text(metadata)
            baseline_path.with_suffix(".jsonl.metadata.json").write_text(metadata)
            output = root / "score.json"
            result = subprocess.run([
                sys.executable, str(ROOT / "evaluate.py"), str(final_path),
                "--baseline", str(baseline_path), "--fixtures", str(custom),
                "--output", str(output),
            ], capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 1)
            self.assertNotIn("sha256:heldout.json", result.stderr)
            self.assertTrue(json.loads(output.read_text())["baseline"]["complete"] is False)

    def test_duplicate_in_l1_is_not_missing_target_failure(self):
        cases = [
            {"id": "short-present", "accepted_texts": ["已阅读"]},
            {"id": "short-missing", "accepted_texts": ["未阅读"]},
        ]
        records = []
        labels = []
        for repetition in (1, 2, 3):
            for stage in ("proposal", "published"):
                records.extend([
                    evaluate.record("short-present", stage, ["已阅读", "已阅读"], repetition=repetition),
                    evaluate.record("short-missing", stage, ["另一个候选"], repetition=repetition),
                ])
                labels.extend([
                    {"case_id": "short-present", "stage": stage, "repetition": repetition,
                     "candidate_text": "已阅读", "label": "natural"},
                    {"case_id": "short-missing", "stage": stage, "repetition": repetition,
                     "candidate_text": "另一个候选", "label": "uncertain"},
                ])
        result = evaluate.evaluate_short_semantics(records, cases, labels, {"short-present": True, "short-missing": False})
        self.assertEqual(result["target_present_count"], 1)
        self.assertEqual(result["target_missing_count"], 1)
        self.assertEqual(result["target_present_recall"], 1.0)
        self.assertEqual(result["target_missing_recall"], 0.0)
        self.assertFalse(result["quality_passed"])

    def test_l1_visible_target_allows_empty_deduplicated_l2_output(self):
        cases = [{"id": "present", "accepted_texts": ["自然短语"]},
                 {"id": "missing", "accepted_texts": ["另一短语"]}]
        records, labels = [], []
        for repetition in (1, 2, 3):
            for stage in ("proposal", "published"):
                records.append(evaluate.record("present", stage, [], repetition=repetition,
                                               visible_candidate_texts=["自然短语"] if stage == "published" else []))
                records.append(evaluate.record("missing", stage, ["另一短语"], repetition=repetition))
                labels.append({"case_id": "missing", "stage": stage, "repetition": repetition,
                               "candidate_text": "另一短语", "label": "natural"})
        result = evaluate.evaluate_short_semantics(records, cases, labels, {"present": True, "missing": False})
        self.assertTrue(result["complete"])
        self.assertEqual(result["target_present_recall"], 1.0)
        self.assertEqual(result["target_missing_recall"], 1.0)
        self.assertTrue(result["quality_passed"])

    def test_short_metrics_reject_uncertain_labels(self):
        cases = [{"id": "short-uncertain", "accepted_texts": ["自然答案"]}]
        records = [
            evaluate.record("short-uncertain", stage, ["自然答案"], repetition=repetition)
            for repetition in (1, 2, 3) for stage in ("proposal", "published")
        ]
        labels = [{
            "case_id": "short-uncertain",
            "stage": stage,
            "repetition": repetition,
            "candidate_text": "自然答案",
            "label": "uncertain",
        } for repetition in (1, 2, 3) for stage in ("proposal", "published")]
        result = evaluate.evaluate_short_semantics(
            records, cases, labels, {"short-uncertain": True}
        )
        self.assertEqual(result["uncertain_label_count"], 6)
        self.assertFalse(result["quality_passed"])

    def test_short_metrics_cannot_pass_by_returning_empty(self):
        cases = [{"id": "short-1", "accepted_texts": ["已阅读"]}]
        records = [
            evaluate.record("short-1", stage, [], repetition=repetition)
            for repetition in (1, 2, 3) for stage in ("proposal", "published")
        ]
        labels = []
        result = evaluate.evaluate_short_semantics(records, cases, labels, {"short-1": True})
        self.assertTrue(result["complete"], "empty but explicitly recorded stages are complete, not successful")
        self.assertFalse(result["quality_passed"])
        self.assertEqual(result["target_present_count"], 1)

    def test_short_metrics_reject_forbidden_negative_candidates(self):
        cases = [{
            "id": "short-negative",
            "accepted_texts": ["自然答案"],
            "forbidden_behavior": {"forbidden_texts": ["明显噪声"]},
        }]
        records = [
            evaluate.record("short-negative", stage, ["明显噪声"], repetition=repetition)
            for repetition in (1, 2, 3) for stage in ("proposal", "published")
        ]
        labels = [{
            "case_id": "short-negative",
            "stage": stage,
            "repetition": repetition,
            "candidate_text": "明显噪声",
            "label": "natural",
        } for repetition in (1, 2, 3) for stage in ("proposal", "published")]
        result = evaluate.evaluate_short_semantics(
            records, cases, labels, {"short-negative": False}
        )
        self.assertEqual(result["forbidden_candidate_count"], 6)
        self.assertFalse(result["quality_passed"])

    def test_short_semantics_requires_three_repetitions_and_both_stages(self):
        cases = [{"id": "short-matrix", "accepted_texts": ["自然答案"]}]
        records = [
            evaluate.record("short-matrix", stage, ["自然答案"], repetition=repetition)
            for repetition in (1, 2, 3) for stage in ("proposal", "published")
            if not (repetition == 3 and stage == "proposal")
        ]
        with self.assertRaises(evaluate.FixtureError):
            evaluate.evaluate_short_semantics(records, cases, [], {"short-matrix": True})

    def test_productive_cli_requires_semantic_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            records = root / "empty.jsonl"
            records.write_text("")
            result = subprocess.run([sys.executable, str(ROOT / "evaluate.py"), str(records),
                "--fixtures", str(ROOT / "productive_short_20261108"),
                "--output", str(root / "score.json")], capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("productive-semantic-input", result.stderr)

    def test_productive_pipeline_preserves_visible_deduplication(self):
        fixture_root = ROOT / "productive_short_20261108"
        manifest, cases = evaluate.load_fixtures(fixture_root)
        present = {case["id"] for case in cases if case["split"] == "heldout"}
        present = set(sorted(present)[:4])
        records = [evaluate.record(case["id"], stage,
            [] if case["id"] in present and stage == "published" else case["accepted_texts"],
            repetition=rep, visible_candidate_texts=case["accepted_texts"])
            for case in cases for stage in manifest["stages"] for rep in (1, 2, 3)]
        score = evaluate.evaluate(records, manifest, fixture_root=fixture_root)
        self.assertAlmostEqual(score["final_two_slot_recall"], 0.8)
        self.assertEqual(score["published_visible_target_recall"], 1.0)
        self.assertTrue(score["quality_passed"], score["quality_gates"])

    def test_model_evidence_matches_observation_identity(self):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / name for name in ("final.jsonl", "baseline.jsonl")]
            metadata = {"provider": "configured-cloud", "provider_host": "test.invalid", "model": "real-model",
                "prompt_hash": "a" * 64, "temperature": 0.3, "response_speed": "standard",
                "tail_slots": 2, "association_enabled": False, "synthetic_fixture_proposals": False,
                "actual_request_parameters": {"model": "real-model", "temperature": 0.3, "max_tokens": 500}}
            for path in paths:
                path.with_suffix(".jsonl.metadata.json").write_text(json.dumps(metadata))
            records = [evaluate.record("example", "published", ["自然答案"])]
            score = evaluate.compare_model_evidence(*paths, None, None, records, records)
            self.assertFalse(score["observation_identity_matches"])
            matching = [dict(records[0], provider=metadata["provider"], model=metadata["model"], prompt_hash=metadata["prompt_hash"])]
            score = evaluate.compare_model_evidence(*paths, None, None, matching, matching)
            self.assertTrue(score["observation_identity_matches"])

    def test_productive_cli_scores_current_and_baseline_records_separately(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            productive_root = ROOT / "productive_short_20261108"
            _, cases = evaluate.load_fixtures(productive_root)
            final_records = [
                evaluate.record(case["id"], stage, case["accepted_texts"], repetition=repetition)
                for case in cases for repetition in (1, 2, 3) for stage in ("proposal", "published")
            ]
            baseline_records = [
                evaluate.record(case["id"], stage, ["非目标"], repetition=repetition)
                for case in cases for repetition in (1, 2, 3) for stage in ("proposal", "published")
            ]
            labels = [{
                "case_id": case["id"],
                "stage": stage,
                "repetition": repetition,
                "candidate_text": candidate,
                "label": "natural",
            } for case in cases for repetition in (1, 2, 3) for stage in ("proposal", "published")
              for candidate in case["accepted_texts"]]
            baseline_labels = [{
                "case_id": case["id"],
                "stage": stage,
                "repetition": repetition,
                "candidate_text": "非目标",
                "label": "natural",
            } for case in cases for repetition in (1, 2, 3) for stage in ("proposal", "published")]
            snapshots = {
                case["id"]: index % 2 == 0
                for index, case in enumerate(cases)
            }
            final_path = root / "final.jsonl"
            baseline_path = root / "baseline.jsonl"
            final_path.write_text("".join(json.dumps(record, ensure_ascii=False) + "\n"
                                             for record in final_records))
            baseline_path.write_text("".join(json.dumps(record, ensure_ascii=False) + "\n"
                                                for record in baseline_records))
            labels_path = root / "labels.json"
            baseline_labels_path = root / "baseline-labels.json"
            snapshots_path = root / "snapshots.json"
            labels_path.write_text(json.dumps(labels, ensure_ascii=False))
            baseline_labels_path.write_text(json.dumps(baseline_labels, ensure_ascii=False))
            snapshots_path.write_text(json.dumps(snapshots, ensure_ascii=False))
            output = root / "score.json"
            result = subprocess.run([
                sys.executable, str(ROOT / "evaluate.py"), str(final_path),
                "--baseline", str(baseline_path), "--fixtures", str(productive_root),
                "--semantic-labels", str(labels_path),
                "--baseline-semantic-labels", str(baseline_labels_path),
                "--l1-snapshots", str(snapshots_path), "--output", str(output),
            ], capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertTrue(output.exists(), result.stderr)
            score = json.loads(output.read_text())
            self.assertTrue(score["quality_passed"])
            self.assertFalse(score["release_quality_passed"])
            self.assertEqual(score["status"], "diagnostic-only")
            self.assertTrue(score["comparison"]["target_present_not_lower"])
            self.assertTrue(score["comparison"]["higher_target_missing_recall"])
            self.assertEqual(score["baseline"]["target_present_recall"], 0.0)

            baseline_path.write_text(final_path.read_text())
            baseline_labels_path.write_text(json.dumps(labels, ensure_ascii=False))
            equal_output = root / "equal-score.json"
            equal_result = subprocess.run([
                sys.executable, str(ROOT / "evaluate.py"), str(final_path),
                "--baseline", str(baseline_path), "--fixtures", str(productive_root),
                "--semantic-labels", str(labels_path),
                "--baseline-semantic-labels", str(baseline_labels_path),
                "--l1-snapshots", str(snapshots_path), "--output", str(equal_output),
            ], capture_output=True, text=True, check=False)
            self.assertEqual(equal_result.returncode, 1, equal_result.stderr)
            equal_score = json.loads(equal_output.read_text())
            self.assertTrue(equal_score["comparison"]["target_present_not_lower"])
            self.assertFalse(equal_score["comparison"]["higher_target_missing_recall"])

            missing_baseline_labels_output = root / "missing-baseline-labels.json"
            missing_baseline_labels_result = subprocess.run([
                sys.executable, str(ROOT / "evaluate.py"), str(final_path),
                "--baseline", str(baseline_path), "--fixtures", str(productive_root),
                "--semantic-labels", str(labels_path),
                "--l1-snapshots", str(snapshots_path),
                "--output", str(missing_baseline_labels_output),
            ], capture_output=True, text=True, check=False)
            self.assertEqual(missing_baseline_labels_result.returncode, 1)
            self.assertIn("productive-baseline-semantic-input", missing_baseline_labels_result.stderr)

    def test_malformed_records_duplicates_and_mixed_identities_fail_closed(self):
        base = evaluate.record(self.heldout[0]["id"], "published", self.heldout[0]["accepted_texts"])
        for field, value, error in (("stage", "suggested", "stage"), ("case_id", "unknown", "unknown-case"),
                                    ("repetition", True, "record-number"), ("repetition", 0, "record-number"),
                                    ("elapsed_us", -1, "record-number"), ("elapsed_us", 1.5, "record-number"),
                                    ("candidate_texts", "你好", "record-candidates"),
                                    ("candidate_texts", [None], "record-candidates"),
                                    ("candidate_texts", [""], "record-candidates"),
                                    ("provider", "", "record-identity"), ("reject_reason", {}, "reject-reason")):
            with self.subTest(field=field, value=value):
                changed = dict(base, **{field: value})
                with self.assertRaisesRegex(evaluate.FixtureError, error):
                    evaluate.evaluate([changed], self.manifest)
        with self.assertRaisesRegex(evaluate.FixtureError, "record-fields"):
            evaluate.evaluate([dict(base, extra=True)], self.manifest)
        with self.assertRaisesRegex(evaluate.FixtureError, "duplicate-stage-record"):
            evaluate.evaluate([base, base], self.manifest)
        for field in ("provider", "model", "prompt_hash"):
            other = dict(base, repetition=2, **{field: "different"})
            with self.assertRaisesRegex(evaluate.FixtureError, "mixed-run-identities"):
                evaluate.evaluate([base, other], self.manifest)


if __name__ == "__main__":
    unittest.main()
