"""Isolated launch-chain tests: fake tools never reach Cargo, Xcode, or a device."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).resolve().parents[2]


class IOSGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory(prefix="lingxi-ios-gates-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.ios = self.root / "workspace with spaces/apple/ios"
        shutil.copytree(SOURCE / "Scripts", self.ios / "Scripts")
        self.events = self.root / "events"
        self.tools = self.root / "tools"
        self.tools.mkdir()
        self.env = {**os.environ, "PATH": f"{self.tools}:{os.environ['PATH']}",
                    "TEST_EVENTS": str(self.events)}
        # Replace only isolated copies of owning checks. Production has no bypass flags.
        for name in ["check-ios-inputs.py", "compare-ios-visuals.py"]:
            (self.ios / "Scripts" / name).write_text(
                'import os,sys\nfrom pathlib import Path\n'
                'with open(os.environ["TEST_EVENTS"], "a") as f: f.write(" ".join(sys.argv[1:])+"\\n")\n'
                'sys.exit(int(os.environ.get("TEST_INPUT_EXIT", "0")))\n')
        for name in ["swift", "xcodebuild"]:
            path = self.tools / name
            path.write_text('#!/bin/bash\nprintf "%s\\n" "' + name + ' $*" >> "$TEST_EVENTS"\n'
                            'exit "${TEST_' + name.upper() + '_EXIT:-0}"\n')
            path.chmod(0o755)
        # Prevent recursive execution of this test in the isolated gate.
        (self.ios / "Tests/Tooling").mkdir(parents=True)
        (self.ios / "Tests/Tooling/test_empty.py").write_text(
            'import unittest\nclass Fixture(unittest.TestCase):\n def test_fixture(self): pass\n')

    def run_gate(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["bash", str(self.ios / "Scripts/run-ios-gates.sh"), *args],
                              env={**self.env, **env}, capture_output=True, text=True, timeout=20)

    def calls(self) -> list[str]:
        return self.events.read_text().splitlines() if self.events.exists() else []

    def test_selection_is_required_and_unknown_options_fail(self) -> None:
        for args in [(), ("--unknown",)]:
            result = self.run_gate(*args)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertEqual(self.calls(), [])

    def test_tooling_does_not_launch_swift_xcode_or_cargo(self) -> None:
        result = self.run_gate("--tooling")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [])
        self.assertIn("NOT RUN", result.stdout)

    def test_missing_prerequisites_keep_failure_and_do_not_launch_builds(self) -> None:
        result = self.run_gate("--simulator", TEST_INPUT_EXIT="29")
        self.assertEqual(result.returncode, 29, result.stderr)
        self.assertEqual(self.calls(), ["prerequisites"])
        self.assertIn("prerequisites FAIL exit=29", result.stdout)
        self.assertNotIn("selected automated checks PASS", result.stdout)

    def test_package_failure_is_not_hidden_by_later_success(self) -> None:
        result = self.run_gate("--simulator", TEST_SWIFT_EXIT="37")
        self.assertEqual(result.returncode, 37, result.stderr)
        self.assertTrue(any(c.startswith("xcodebuild ") for c in self.calls()))
        self.assertIn("package FAIL exit=37", result.stdout)

    def test_simulator_failure_skips_bundle_and_visual_success(self) -> None:
        result = self.run_gate("--simulator", TEST_XCODEBUILD_EXIT="65")
        self.assertEqual(result.returncode, 65, result.stderr)
        self.assertNotIn("bundle", self.calls())
        self.assertNotIn("compare", self.calls())
        self.assertIn("simulator FAIL exit=65", result.stdout)

    def test_current_receipt_route_checks_before_and_after_full_suite(self) -> None:
        receipt = self.root / "current receipt.json"
        result = self.run_gate("--simulator", "--current-receipt", str(receipt),
                               "--destination", "existing-simulator")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        self.assertEqual(calls[0], "prerequisites --current-receipt " + str(receipt))
        self.assertEqual(calls.count(calls[0]), 2)
        command = next(c for c in calls if c.startswith("xcodebuild "))
        self.assertIn("existing-simulator", command)
        self.assertNotIn("-only-testing", command)
        self.assertIn("-enableCodeCoverage YES", command)
        self.assertTrue(any(c.startswith("bundle ") for c in calls))

    def test_current_receipt_failure_does_not_launch_builds(self) -> None:
        result = self.run_gate("--simulator", "--current-receipt", "missing.json", TEST_INPUT_EXIT="29")
        self.assertEqual(result.returncode, 29, result.stderr)
        self.assertEqual(self.calls(), ["prerequisites --current-receipt missing.json"])

    def test_selected_simulator_checks_are_concrete_unsigned_and_offline(self) -> None:
        result = self.run_gate("--simulator")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls()
        self.assertEqual(self.calls()[0], "prerequisites")
        command = next(c for c in self.calls() if c.startswith("xcodebuild "))
        for value in ["C43F405F-6C9F-4CFA-BEC9-5E479DC987CD", "CODE_SIGNING_ALLOWED=NO",
                      "KeyboardFlowIntegrationTests", "KeyboardVisualEvidenceTests", "-disableAutomaticPackageResolution"]:
            self.assertIn(value, command)
        self.assertIn("--enable-code-coverage", next(c for c in calls if c.startswith("swift ")))
        self.assertEqual([call.split()[0] for call in calls[-3:]], ["results", "bundle", "compare"])
        self.assertIn("selected automated checks PASS", result.stdout)
        self.assertIn("NOT RUN", result.stdout)
        self.assertNotIn("READY_FOR_SHIP", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
