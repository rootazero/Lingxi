"""路径前缀混淆、越界与机器路径泄漏回归。"""
import importlib
import importlib.util
from pathlib import Path
import tempfile
import unittest


class EvidencePathsTest(unittest.TestCase):
    def api(self):
        name = "lingxi_experiments.evidence_paths"
        self.assertIsNotNone(importlib.util.find_spec(name), "evidence paths missing")
        return importlib.import_module(name)

    def test_component_prefix_and_embedded_argument(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            self.assertEqual(api.map_path("/old/repo a/data/x", {"/old/repo a": root},
                                          (root,)), root / "data/x")
            self.assertEqual(api.public_argument("--target-dir=/old/repo a/target",
                             {"/old/repo a": "${SOURCE}"}),
                             "--target-dir=${SOURCE}/target")
            with self.assertRaises(ValueError):
                api.public_argument("/old/repository/x", {"/old/repo": "${SOURCE}"})

    def test_reject_parent_and_symlink_escape(self):
        api = self.api()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "root"
            root.mkdir()
            (root / "escape").symlink_to(Path(tmp))
            for path in ["/old/root/../x", "/old/root/escape/x"]:
                with self.subTest(path=path), self.assertRaises(ValueError):
                    api.map_path(path, {"/old/root": root}, (root,))

    def test_longest_component_prefix_and_literal_argument(self):
        api = self.api()
        self.assertEqual(api.public_argument("/old/repo/data/x",
                         {"/old/repo": "${SOURCE}", "/old/repo/data": "${DATA}"}),
                         "${DATA}/x")
        self.assertEqual(api.public_argument("correction_penalty=-3", {}),
                         "correction_penalty=-3")
