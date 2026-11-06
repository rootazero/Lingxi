"""Comparison math is evidence, never a pixel-nonempty parity gate."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import time
import unittest
from PIL import Image

SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/compare-ios-visuals.py"


class VisualComparisonTests(unittest.TestCase):
    def setUp(self) -> None:
        self.assertTrue(SCRIPT.is_file(), "missing actual production/native comparison")
        spec = importlib.util.spec_from_file_location("ios_visuals", SCRIPT)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def test_final_fix_evidence_never_overwrites_previous_captures(self) -> None:
        ios = SCRIPT.parents[1]
        self.assertEqual(self.module.CAPTURES, ios / '.build/final-fix/visual-evidence')
        self.assertEqual(self.module.COMPARISONS, ios / '.build/final-fix/visual-comparison')
        self.assertEqual(self.module.DURABLE.name, '2026-11-07-ios27-final-fix-canvas')
        runner = (SCRIPT.parent / 'run-ios-gates.sh').read_text()
        self.assertIn('.build/final-fix/visual-evidence-run', runner)

    def test_equal_pixels_are_not_automatic_acceptance(self) -> None:
        image = Image.new("RGB", (2, 2), "white")
        stats = self.module.pixel_metrics(image, image)
        self.assertEqual(stats["meanAbsoluteChannelDifference"], 0)
        self.assertEqual(stats["fractionPixelsDifferent"], 0)
        self.assertEqual(stats["acceptance"], "OPEN_REQUIRES_REVIEW")

    def test_difference_metrics_measure_actual_corresponding_pixels(self) -> None:
        a = Image.new("RGB", (2, 2), "white")
        b = a.copy()
        b.putpixel((0, 0), (0, 0, 0))
        stats = self.module.pixel_metrics(a, b)
        self.assertEqual(stats["fractionPixelsDifferent"], 0.25)
        self.assertEqual(stats["meanAbsoluteChannelDifference"], 63.75)

    def test_different_sizing_is_not_resampled_into_false_match(self) -> None:
        with self.assertRaisesRegex(ValueError, "size"):
            self.module.pixel_metrics(Image.new("RGB", (2, 2)), Image.new("RGB", (3, 2)))

    def test_missing_stale_altered_or_mislabelled_captures_fail(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.module.CAPTURES = root
            self.module.ROOT = root
            with self.assertRaisesRegex(ValueError, "missing/stale"):
                self.module.check_capture("test", "idle", 0)
            image = root / "test-idle.png"
            Image.new("RGB", (2, 2), "white").save(image)
            (root / "Canvas.swift").write_text("original production source")
            metadata = {"pngSHA256": hashlib.sha256(image.read_bytes()).hexdigest(),
                        "kind": "hostless-production-UIKit-layers", "materialBackdropCaptured": False,
                        "sourceSHA256": {"Canvas.swift": hashlib.sha256((root / "Canvas.swift").read_bytes()).hexdigest()}}
            path = root / "test-idle.json"
            path.write_text(json.dumps(metadata))
            self.module.check_capture("test", "idle", 0)
            with self.assertRaisesRegex(ValueError, "missing/stale"):
                self.module.check_capture("test", "idle", time.time() + 1)
            (root / "Canvas.swift").write_text("changed production source")
            with self.assertRaisesRegex(ValueError, "source changed"):
                self.module.check_capture("test", "idle", 0)
            path.write_text(json.dumps({**metadata, "sourceSHA256": {}, "materialBackdropCaptured": True}))
            with self.assertRaisesRegex(ValueError, "capture kind/material"):
                self.module.check_capture("test", "idle", 0)
            path.write_text(json.dumps(metadata))
            image.write_bytes(b"altered screenshot")
            with self.assertRaisesRegex(ValueError, "image SHA256"):
                self.module.check_capture("test", "idle", 0)

    def test_surface_geometry_uses_logical_points(self) -> None:
        result = self.module.geometry_difference([1, 2, 3, 4], [2, 4, 6, 8])
        self.assertEqual(result, [1, 2, 3, 4])


if __name__ == '__main__':
    unittest.main(verbosity=2)
