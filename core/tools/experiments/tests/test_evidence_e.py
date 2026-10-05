"""E 版本、失败尝试和测量身份不能混成最终成功。"""
import importlib
import importlib.util
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture, put
from lingxi_experiments.json_io import sha256


class EvidenceETest(unittest.TestCase):
    def api(self):
        name = "lingxi_experiments.evidence_e"
        self.assertIsNotNone(importlib.util.find_spec(name), "E adapter missing")
        return importlib.import_module(name)

    def test_retry_not_counted_as_final_success(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, roots, mappings = run_fixture(root, "old")
            source = roots["ARCHIVE"] / "experiments"
            final = roots["ARCHIVE"] / "e-batch/quality"
            final.mkdir(parents=True)
            (source / "old").rename(final / "final")
            mappings["/old/source/data/experiments"] = source
            mappings["/old/quality"] = final
            put(final / "index.json", {"final": {"directory": "/old/quality/final", "scheme": "quanpin"}})
            run_fixture(root, "old")
            groups = api.collect_e(roots["ARCHIVE"], root, mappings)
            self.assertEqual(sum(g["final"] and g["status"] == "success" and
                                 g["group_id"].startswith("e-batch/quality/") for g in groups), 1)
            self.assertTrue(any(g["status"] == "superseded" for g in groups))

    def test_frozen_and_measured_sources_stay_distinct(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, roots, mappings = run_fixture(root, "old")
            put(roots["ARCHIVE"] / "e-batch/scans-v2/frozen-config.json",
                {"schema_version": 1, "source_commit": "7" * 40,
                 "selected_cross_passes": False, "evidence": {}})
            groups = api.collect_e(roots["ARCHIVE"], root, mappings)
            frozen = next(g for g in groups if g["group_id"] == "e-batch/scans-v2/frozen")
            self.assertEqual(frozen["source_commit"], "7" * 40)
            self.assertFalse(frozen["selected_cross_passes"])

    def test_initial_snapshot_alias_preserves_relative_subdirectories(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, roots, mappings = run_fixture(root)
            parent = roots["ARCHIVE"] / "e-batch/errors"
            correct = parent / "nested/trace.txt"
            correct.parent.mkdir(parents=True)
            correct.write_text("original nested trace")
            (parent / "trace.txt").write_text("different trace")
            snapshot = parent / "initial-classification"
            put(snapshot / "success.json", {"artifacts": {"nested/trace.txt": sha256(correct)}})
            groups = api.collect_e(roots["ARCHIVE"], root, mappings)
            found = next(g for g in groups if g["group_id"] == "e-batch/errors/initial-classification")
            item = next(r for r in found["outputs"] if r["sha256"] == sha256(correct))
            self.assertEqual(item["path"], "e-batch/errors/nested/trace.txt")

    def test_preserved_binaries_and_archive_manifest_are_referenced(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _, roots, mappings = run_fixture(root)
            binary = roots["ARCHIVE"] / "binary"
            binary.write_bytes(b"original executable fixture")
            put(roots["ARCHIVE"] / "archive-manifest.json", {"artifacts": {"binary": sha256(binary)}})
            put(roots["ARCHIVE"] / "binary-map.json", [{"original": "/old/binary",
                "archived": str(binary), "sha256": sha256(binary)}])
            groups = api.collect_e(roots["ARCHIVE"], root, mappings)
            found = next((g for g in groups if g["group_id"] == "e-archive"), None)
            self.assertIsNotNone(found)
            self.assertTrue(any(r.get("artifact_kind") == "executable" and
                                r["sha256"] == sha256(binary) for r in found["outputs"]))

    def test_same_final_directory_retry_requires_index_selection(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            selected, roots, mappings = run_fixture(root, "selected")
            retry, _, _ = run_fixture(root, "retry")
            final = roots["ARCHIVE"] / "e-batch/quality"
            final.mkdir(parents=True)
            selected.rename(final / "selected")
            retry.rename(final / "unselected-retry")
            mappings["/old/quality"] = final
            put(final / "index.json", {"selected": {
                "directory": "/old/quality/selected", "scheme": "quanpin",
                "success_sha256": sha256(final / "selected/success.json")}})
            groups = api.collect_e(roots["ARCHIVE"], root, mappings)
            self.assertEqual(api.counts_e(groups)["quality_runs"], 1)
            other = next(g for g in groups if g["group_id"].endswith("unselected-retry"))
            self.assertFalse(other["final"])
            self.assertEqual(other["status"], "superseded")
