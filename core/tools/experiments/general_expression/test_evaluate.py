import hashlib
import json
from collections import Counter
import tempfile
import unittest
from pathlib import Path

import evaluate


class EvaluationTests(unittest.TestCase):
    def test_frozen_coverage_and_stage_scoring(self):
        root = Path(__file__).parent
        manifest, cases = evaluate.load_fixtures(root)
        positives = [case for case in cases if case["split"] == "heldout"]
        self.assertGreaterEqual(len(positives), 80)
        negatives = [case for case in cases if case["split"] == "negative"]
        self.assertGreaterEqual(len(negatives), 40)
        negative_dimensions = Counter(case["forbidden_behavior"][0] for case in negatives)
        self.assertEqual(len(negative_dimensions), 10)
        self.assertEqual(set(negative_dimensions.values()), {4})
        category_counts = evaluate.validate_cases(cases, manifest)
        self.assertEqual(len(category_counts), 8)
        self.assertGreaterEqual(min(category_counts.values()), 20)

        proposals = [evaluate.record(case["id"], "proposal", case["accepted_texts"]) for case in positives]
        published = [evaluate.record(case["id"], "published", case["accepted_texts"]) for case in positives]
        proposed_score = evaluate.evaluate(proposals, manifest)
        published_score = evaluate.evaluate(published, manifest)
        self.assertEqual(proposed_score["published_recall"], 0)
        self.assertEqual(proposed_score["stage_recall"]["proposal"], 1)
        self.assertEqual(published_score["published_recall"], 1)
        self.assertEqual(published_score["final_two_slot_recall"], 1)
        repeated = [*published, *(evaluate.record(case["id"], "published", [], repetition=2) for case in positives)]
        self.assertEqual(evaluate.evaluate(repeated, manifest)["published_recall"], 0.5)

    def test_sha_mutation_fails_closed(self):
        root = Path(__file__).parent
        manifest, _ = evaluate.load_fixtures(root)
        changed = json.loads(json.dumps(manifest))
        changed["files"]["dev.json"] = "0" * 64
        with self.assertRaisesRegex(evaluate.FixtureError, "sha256"):
            evaluate.load_fixtures(root, changed)

    def test_family_leakage_and_duplicate_ids_fail_closed(self):
        root = Path(__file__).parent
        manifest, cases = evaluate.load_fixtures(root)
        mutated = json.loads(json.dumps(cases))
        dev = next(case for case in mutated if case["split"] == "dev")
        heldout = next(case for case in mutated if case["split"] == "heldout")
        heldout["family"] = dev["family"]
        with self.assertRaisesRegex(evaluate.FixtureError, "family-leakage"):
            evaluate.validate_cases(mutated)

        duplicate = json.loads(json.dumps(cases))
        duplicate[1]["id"] = duplicate[0]["id"]
        with self.assertRaisesRegex(evaluate.FixtureError, "duplicate-id"):
            evaluate.validate_cases(duplicate)

    def test_malformed_fixture_case_fails_closed(self):
        root = Path(__file__).parent
        manifest, _ = evaluate.load_fixtures(root)
        with tempfile.TemporaryDirectory() as directory:
            temp_root = Path(directory)
            for name in ("dev.json", "heldout.json", "negative.json"):
                (temp_root / name).write_bytes((root / name).read_bytes())
            changed = json.loads((temp_root / "dev.json").read_text())
            changed[0] = None
            raw = json.dumps(changed, ensure_ascii=False).encode()
            (temp_root / "dev.json").write_bytes(raw)
            manifest["files"]["dev.json"] = hashlib.sha256(raw).hexdigest()
            with self.assertRaisesRegex(evaluate.FixtureError, "fixture-split"):
                evaluate.load_fixtures(temp_root, manifest)

    def test_missing_category_and_invalid_reading_fail_closed(self):
        root = Path(__file__).parent
        _, cases = evaluate.load_fixtures(root)
        missing = [case for case in cases if case["category"] != "daily_short"]
        with self.assertRaisesRegex(evaluate.FixtureError, "category-coverage"):
            evaluate.validate_cases(missing)

        bad_reading = json.loads(json.dumps(cases))
        positive = next(case for case in bad_reading if case["accepted_texts"])
        positive["accepted_readings"][positive["accepted_texts"][0]] = []
        with self.assertRaisesRegex(evaluate.FixtureError, "reading"):
            evaluate.validate_cases(bad_reading)

    def test_unknown_stage_and_malformed_records_fail_closed(self):
        root = Path(__file__).parent
        manifest, cases = evaluate.load_fixtures(root)
        case = next(case for case in cases if case["split"] == "heldout")
        record = evaluate.record(case["id"], "published", case["accepted_texts"])
        record["stage"] = "suggested"
        with self.assertRaisesRegex(evaluate.FixtureError, "stage"):
            evaluate.evaluate([record], manifest)


if __name__ == "__main__":
    unittest.main()
