"""终审C1/I5：输出错误不得破坏输入或替换有效公开包。"""
import inspect
import json
from pathlib import Path
import tempfile
import unittest
from evidence_common import run_fixture, put
from test_evidence_verify import make_index
from lingxi_experiments.evidence_extract import extract_run
from lingxi_experiments.evidence_publish import publish_index
from lingxi_experiments.evidence_index import main


def publish(index, output, roots):
    options = {"roots": roots} if "roots" in inspect.signature(publish_index).parameters else {}
    return publish_index(index, output, **options)


class FinalOutputTest(unittest.TestCase):
    def test_verify_report_cannot_overwrite_evidence_or_index(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp).resolve())
            output = Path(tmp) / "published/d.json"
            publish(make_index(extract_run(directory, roots, mappings)), output, roots)
            roots_file = put(Path(tmp) / "roots.json", {k: str(v) for k, v in roots.items()})
            for target in (directory / "success.json", output, roots_file):
                before = target.read_bytes()
                result = main(["verify", "--index", str(output), "--roots", str(roots_file),
                               "--scope", "full", "--report", str(target)])
                self.assertNotEqual(result, 0)
                self.assertEqual(target.read_bytes(), before)

    def test_mismatched_receipt_keeps_existing_package(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp).resolve())
            output = Path(tmp) / "published/d.json"
            publish(make_index(extract_run(directory, roots, mappings)), output, roots)
            before = {p: p.read_bytes() for p in output.parent.rglob("*") if p.is_file()}
            (directory / "report.json").write_text("{}")
            with self.assertRaises(ValueError):
                publish(make_index(extract_run(directory, roots, mappings)), output, roots)
            self.assertEqual(before, {p: p.read_bytes() for p in output.parent.rglob("*") if p.is_file()})

    def test_missing_coverage_keeps_existing_package(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp).resolve())
            output = Path(tmp) / "published/d.json"
            value = make_index(extract_run(directory, roots, mappings))
            publish(value, output, roots)
            before = output.read_bytes()
            value["coverage"] = {"expected": {"measurements": 2},
                                "observed": {"measurements": 2}}
            with self.assertRaises(ValueError):
                publish(value, output, roots)
            self.assertEqual(output.read_bytes(), before)

    def test_extract_refuses_archive_output_before_writing(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory, roots, mappings = run_fixture(Path(tmp).resolve())
            mapping = put(Path(tmp) / "mapping.json", {k: str(v) for k, v in mappings.items()})
            target = directory / "success.json"
            before = target.read_bytes()
            result = main(["extract", "--batch", "d", "--repo", str(roots["REPO"]),
                           "--archive", str(roots["ARCHIVE"]), "--mapping", str(mapping),
                           "--output", str(target)])
            self.assertNotEqual(result, 0)
            self.assertEqual(target.read_bytes(), before)
