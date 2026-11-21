import hashlib
import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Scripts" / "compare-ipad-panels.py"
spec = importlib.util.spec_from_file_location("compare_ipad_panels", SCRIPT)
compare = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = compare
spec.loader.exec_module(compare)


class CompareIPadPanelsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.reference = self.root / "reference.png"
        Image.new("RGB", (4, 4), (10, 20, 30)).save(self.reference)

    def tearDown(self):
        self.temp.cleanup()

    def test_identical_crop_is_zero(self):
        result = compare.compare_images(
            self.reference, self.reference, (0, 0, 4, 4), (0, 0, 4, 4),
            self.root / "output",
        )
        self.assertEqual(result["fractionPixelsDifferent"], 0)
        self.assertEqual(result["meanAbsoluteChannelDifference"], 0)
        self.assertEqual(result["maxChannelDifference"], 0)

    def test_one_pixel_change_is_counted(self):
        actual = self.root / "actual.png"
        image = Image.new("RGB", (4, 4), (10, 20, 30))
        image.putpixel((0, 0), (11, 20, 30))
        image.save(actual)
        result = compare.compare_images(
            self.reference, actual, (0, 0, 4, 4), (0, 0, 4, 4),
            self.root / "output",
        )
        self.assertEqual(result["fractionPixelsDifferent"], 1 / 16)
        self.assertEqual(result["maxChannelDifference"], 1)

    def test_size_mismatch_refuses_resampling(self):
        actual = self.root / "actual.png"
        Image.new("RGB", (5, 4)).save(actual)
        with self.assertRaises(ValueError):
            compare.compare_images(
                self.reference, actual, (0, 0, 4, 4), (0, 0, 5, 4),
                self.root / "output",
            )

    def test_out_of_bounds_crop_fails(self):
        with self.assertRaises(ValueError):
            compare.compare_images(
                self.reference, self.reference, (1, 1, 4, 4), (0, 0, 4, 4),
                self.root / "output",
            )

    def test_reference_is_never_overwritten(self):
        before = hashlib.sha256(self.reference.read_bytes()).hexdigest()
        with self.assertRaises(ValueError):
            compare.compare_images(
                self.reference, self.reference, (0, 0, 4, 4), (0, 0, 4, 4),
                self.root,
            )
        self.assertEqual(hashlib.sha256(self.reference.read_bytes()).hexdigest(), before)


if __name__ == "__main__":
    unittest.main()
