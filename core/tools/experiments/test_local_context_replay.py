"""Original toys only; run with python -I (no third-party text fixtures)."""
import importlib.util
import pathlib
import unittest

SPEC = importlib.util.spec_from_file_location("replay", pathlib.Path(__file__).with_name("local_context_replay.py"))
replay = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(replay)


class ReplayTests(unittest.TestCase):
    def test_headerless_pool_preserves_order_and_checks_baseline(self):
        row = "toy\tcontext\t前文\t前文\tjia\t甲\t前文\t乙\t乙\t甲\n"
        parsed = replay.parse_pools(row)
        self.assertIn(("toy", "context"), parsed)
        self.assertEqual(parsed[("toy", "context")]["candidates"], ["乙", "甲"])
        self.assertEqual(parsed[("toy", "context")]["context"], "前文")
        for invalid in [row + row, row.replace("\t乙\t乙", "\t丙\t乙"), "id\tcontext\n", row.replace("\tcontext\t", "\tunknown\t")]:
            with self.assertRaises(ValueError):
                replay.parse_pools(invalid)

    def test_source_mapping_uses_full_original_record_not_case_hash(self):
        source = "# text\tquanpin\txiaohe\n前文甲。\tqianwenjia\tqmwj\n另文乙。\tlingwenyi\tlywj\n"
        cases = [{"id": "case1", "context": "前", "gold": "文"}, {"id": "case2", "context": "前文", "gold": "甲"}]
        mapping = replay.source_mapping(source, cases)
        self.assertEqual(len(mapping), 2)
        self.assertEqual(mapping[0]["source_id"], mapping[1]["source_id"])
        self.assertEqual(mapping[0]["source_row"], 1)
        self.assertEqual(len(mapping[0]["source_id"]), 64)
        for bad_source in [source + "前文甲。\tother\tkeys\n", "no schema\n"]:
            with self.assertRaises(ValueError):
                replay.source_mapping(bad_source, cases)
        with self.assertRaises(ValueError):
            replay.source_mapping(source, [{"id": "missing", "context": "不存在", "gold": "甲"}])

    def test_metrics_count_absent_targets_wrong_changes_and_zero_changes(self):
        rows = [
            {"gold": "甲", "candidates": ["乙", "甲"], "winner": 1},
            {"gold": "甲", "candidates": ["甲", "乙"], "winner": None},
            {"gold": "甲", "candidates": ["乙", "丙"], "winner": 1},
            {"gold": "甲", "candidates": ["甲", "乙"], "winner": 1},
        ]
        result = replay.metrics(rows)
        self.assertIn("cases", result)
        self.assertEqual([result[k] for k in ["cases", "baseline_correct", "reranked_correct", "pool_hit", "rescues", "breaks", "wrong_changed", "changed"]], [4, 2, 2, 3, 1, 1, 2, 3])
        self.assertEqual(result["accuracy_when_changed"], 1 / 3)
        self.assertEqual(result["baseline_mrr"], 0.625)
        self.assertEqual(result["reranked_mrr"], 0.625)
        self.assertIsNone(replay.metrics([rows[1]])["accuracy_when_changed"])
        with self.assertRaises(ValueError):
            replay.metrics([])

    def test_cluster_resampling_is_paired_case_weighted_not_independent(self):
        import numpy as np
        # Cluster A has three cases with one rescue; B has one break.
        rows = [("B", 1, 0), ("A", 0, 1), ("A", 1, 1), ("A", 0, 0)]
        result = replay.bootstrap(rows, np)
        self.assertIn("ci95", result)
        draws = np.random.default_rng(20261110).multinomial(2, [0.5, 0.5], size=10000)
        gains = (draws[:, 0] - draws[:, 1]) / (3 * draws[:, 0] + draws[:, 1])
        self.assertEqual(result["ci95"], np.quantile(gains, [0.025, 0.975], method="linear").tolist())
        self.assertEqual(result["cluster_sizes"], {"A": 3, "B": 1})
        self.assertEqual(result, replay.bootstrap(list(reversed(rows)), np))
        self.assertEqual(result["ci95"], [-1.0, 1 / 3])
        with self.assertRaises(ValueError):
            replay.bootstrap([], np)


if __name__ == "__main__":
    unittest.main()
