"""Focused regressions for baseline comparability and source-family isolation."""

from __future__ import annotations

import copy
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import calibrate  # noqa: E402
import test_calibrate as fixture  # noqa: E402


class FocusedCorrectionTest(unittest.TestCase):
    def test_600_accepted_unknown_baselines_measure_but_never_activate(self):
        cases, responses = fixture._bucket_400_success()
        for case in cases:
            case["baseline_top1"] = ""

        result = calibrate.evaluate(cases, responses)
        bucket = next(iter(result["buckets"].values()))

        self.assertEqual(result["summary"]["dev_total_valid"], 200)
        self.assertEqual(result["summary"]["heldout_total_valid"], 400)
        self.assertEqual(bucket["heldout"]["successes"], 400)
        self.assertEqual(bucket["heldout"]["precision_trials"], 400)
        self.assertEqual(bucket["heldout"]["baseline_unknown_cases"], 400)
        self.assertEqual(bucket["precision_x10000"], 10000)
        self.assertFalse(bucket["analytical_eligible"])
        self.assertFalse(bucket["activated"])
        self.assertTrue(any("baseline_unknown" in reason for reason in bucket["activation_reasons"]))

    def test_source_family_cross_split_veto_spans_buckets(self):
        cases, responses = fixture._bucket_400_success()
        dev_source = cases[0]["original_source"]
        variant = fixture._positive(
            "cross-family-variant",
            split="heldout",
            original_source=dev_source,
            identity=fixture._identity(model="mod-cross"),
            keys="abcdefgh",
            baseline="abcdefgh",
            expected="variant",
            expected_text="variant",
            category="homophone",
            allowed_edits=[{"from": 2, "to": 2, "replace": "z"}],
        )
        cases.append(variant)
        responses.append(fixture._success_response(variant))

        result = calibrate.evaluate(cases, responses)

        self.assertEqual(result["summary"]["source_family_leakage_count"], 1)
        self.assertTrue(result["summary"]["input_errors"])
        self.assertEqual(result["summary"]["buckets_activated"], 0)
        self.assertTrue(any(
            "source_family_cross_split_veto" in reason
            for bucket in result["buckets"].values()
            for reason in bucket["activation_reasons"]
        ))

    def test_category_metadata_cannot_escape_semantic_dedup(self):
        cases, responses = fixture._bucket_400_success()
        original = next(case for case in cases if case["split"] == "heldout")
        duplicate = copy.deepcopy(original)
        duplicate["case_id"] = "same-semantic-different-category"
        duplicate["category"] = "metadata-only"
        cases.append(duplicate)
        responses.append(fixture._success_response(duplicate))

        result = calibrate.evaluate(cases, responses)

        bucket = next(iter(result["buckets"].values()))
        self.assertGreater(bucket["heldout"]["duplicates"], 0)
        self.assertEqual(bucket["heldout"]["precision_trials"], 400)
        self.assertEqual(result["summary"]["source_family_leakage_count"], 0)
        self.assertFalse(bucket["activated"])

    def test_original_source_must_be_nonempty(self):
        case = fixture._positive("missing-source", original_source="")
        result = calibrate.evaluate([case], [fixture._success_response(case)])
        self.assertEqual(result["summary"]["cases_valid"], 0)
        self.assertIn("invalid_original_source", result["rejected_cases"][0]["reason"])

    def test_prohibited_category_acceptance_vetoes_an_otherwise_eligible_bucket(self):
        for category in ("pii", "freegen", "homophone", "free-gen", "out-of-bounds"):
            with self.subTest(category=category):
                cases, responses = fixture._bucket_400_success()
                for case in cases:
                    case["category"] = category
                result = calibrate.evaluate(cases, responses)
                bucket = next(iter(result["buckets"].values()))
                self.assertEqual(result["summary"]["cases_rejected"], 0)
                self.assertEqual(bucket["false_accept_count"], 600)
                self.assertEqual(result["summary"]["buckets_activated"], 0)
                self.assertIsNone(bucket["runtime_profile"])

    def test_split_process_metadata_is_unverified(self):
        case = fixture._positive("metadata", baseline="")
        result = calibrate.evaluate([case], [])
        manifest = result["summary"]["split_manifest"]
        self.assertIsNone(manifest["split_frozen"])
        self.assertIsNone(manifest["heldout_used_for_tuning"])
        self.assertFalse(manifest["operator_declarations"]["split_frozen"]["declared"])
        self.assertFalse(manifest["operator_declarations"]["heldout_used_for_tuning"]["declared"])
        self.assertFalse(manifest["operator_declarations"]["split_frozen"]["verified"])
        self.assertFalse(manifest["operator_declarations"]["heldout_used_for_tuning"]["verified"])


if __name__ == "__main__":
    unittest.main()
