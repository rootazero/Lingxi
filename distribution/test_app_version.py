import shutil
import tempfile
import unittest
from pathlib import Path

try:
    from . import app_version
except ImportError:
    import app_version


class AppVersionTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name)
        for path, *_ in app_version.PLACES:
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(app_version.REPO / path, self.repo / path)

    def read(self, path):
        return (self.repo / path).read_text(encoding="utf-8")

    def test_every_platform_has_the_same_version(self):
        app_version.current()

    def test_a_new_version_reaches_every_platform(self):
        app_version.write("27.3.1", self.repo)
        self.assertEqual(app_version.current(self.repo), "27.3.1")
        for path, *_ in app_version.PLACES:
            self.assertIn("27.3.1", self.read(path), path)
        self.assertIn("versionCode = 270301\n", self.read("platform-only/android/app/build.gradle.kts"))
        self.assertIn("<string>270301</string>", self.read("apple/ios/LingxiKeyboard/Info.plist"))

    def test_one_platform_left_behind_is_reported(self):
        app_version.write("27.3.1", self.repo)
        path = self.repo / "nsh/desktop/nsh.json"
        path.write_text(path.read_text(encoding="utf-8").replace("27.3.1", "27.2.28"), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "nsh/desktop/nsh.json: found 27.2.28"):
            app_version.current(self.repo)

    def test_a_bad_version_changes_nothing(self):
        before = {path: self.read(path) for path, *_ in app_version.PLACES}
        for version in ["27.03.1", "27.2.30", "27.3.1.2", "0.1.0"]:
            with self.assertRaises(ValueError):
                app_version.write(version, self.repo)
        self.assertEqual({path: self.read(path) for path in before}, before)

    def test_build_numbers_grow_with_every_release(self):
        versions = ["26.12.27", "26.12.28", "27.3.1", "27.3.2", "27.3.10", "27.10.1"]
        builds = [int(app_version.build_number(version)) for version in versions]
        self.assertEqual(builds, sorted(set(builds)))


if __name__ == "__main__":
    unittest.main()
