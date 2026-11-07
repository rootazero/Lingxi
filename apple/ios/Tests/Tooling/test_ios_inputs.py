"""Boundary tests for provenance/metadata auditing; no toolchain subprocesses."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/check-ios-inputs.py"


class IOSInputsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.assertTrue(SCRIPT.is_file(), "missing owning prerequisite auditor")
        spec = importlib.util.spec_from_file_location("ios_inputs", SCRIPT)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def test_missing_or_changed_artifact_is_not_admitted(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            with self.assertRaisesRegex(ValueError, "missing"):
                self.module.verify_files(root, {"sample.lx": "0" * 64})
            (root / "sample.lx").write_bytes(b"not the admitted dictionary")
            with self.assertRaisesRegex(ValueError, "SHA256"):
                self.module.verify_files(root, {"sample.lx": "0" * 64})

    def test_complete_dictionary_manifest_is_required_and_verified(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            files = {}
            for name, data in {
                "base.lx": b"base",
                "domain.lx": b"domain",
                "NOTICE-base.txt": b"base notice",
                "NOTICE-domain.txt": b"domain notice",
            }.items():
                path = root / name
                path.write_bytes(data)
                files[name] = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            (root / "dictionary-manifest.json").write_text(json.dumps({
                "schema": 1, "complete": True, "files": files
            }))
            self.module.verify_complete_dictionary(root)
            (root / "domain.lx").write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "manifest mismatch"):
                self.module.verify_complete_dictionary(root)

    def test_complete_dictionary_must_match_shared_source(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            source = root / "source"
            bundle = root / "bundle"
            source.mkdir()
            bundle.mkdir()
            files = {}
            for name, data in {
                "base.lx": b"base",
                "domain.lx": b"domain",
                "NOTICE-base.txt": b"base notice",
                "NOTICE-domain.txt": b"domain notice",
            }.items():
                (source / name).write_bytes(data)
                (bundle / name).write_bytes(data)
                files[name] = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            (bundle / "dictionary-manifest.json").write_text(json.dumps({
                "schema": 1, "complete": True, "files": files
            }))
            self.module.verify_complete_dictionary(bundle, source)
            (bundle / "domain.lx").write_bytes(b"different")
            (bundle / "dictionary-manifest.json").write_text(json.dumps({
                "schema": 1, "complete": True, "files": {
                    **files,
                    "domain.lx": {"bytes": 9, "sha256": hashlib.sha256(b"different").hexdigest()},
                }
            }))
            with self.assertRaisesRegex(ValueError, "differs from shared source"):
                self.module.verify_complete_dictionary(bundle, source)

    def test_native_archive_platform_is_rejected_for_simulator(self) -> None:
        with self.assertRaisesRegex(ValueError, "platform"):
            self.module.verify_platform("platform 1\nminos 14.0", simulator=True)
        self.module.verify_platform("platform 7\nminos 14.0", simulator=True)
        self.module.verify_platform("cmd LC_VERSION_MIN_IPHONEOS\nversion 10.0", simulator=False)

    def test_forbidden_symbols_fail_but_plain_local_engine_is_allowed(self) -> None:
        self.module.verify_symbols("_lx_host_create\n_UIKit_UIView")
        for symbol in ["_SecItemAdd", "_OBJC_CLASS_$_NSURLSession", "_AVAudioRecorder", "_UIPasteboard", "_CloudProvider"]:
            with self.assertRaisesRegex(ValueError, "forbidden"):
                self.module.verify_symbols(symbol)

    def test_zero_test_selection_cannot_look_green(self) -> None:
        summary = {"result": "Passed", "failedTests": 0, "skippedTests": 0}
        with self.assertRaisesRegex(ValueError, "selected suite"):
            self.module.verify_results(summary, {"testNodes": []})
        suites = [
            {"name": name, "nodeType": "Test Suite", "children": [
                {"nodeType": "Test Case", "result": "Passed"} for _ in range(count)]}
            for name, count in [("KeyboardFlowIntegrationTests", 9), ("KeyboardVisualEvidenceTests", 1),
                                ("RustFFISmokeTests", 2), ("BuildConfigurationTests", 9)]]
        self.module.verify_results(summary, {"testNodes": suites})
        for count in ["failedTests", "skippedTests"]:
            with self.assertRaisesRegex(ValueError, "failed/skipped"):
                self.module.verify_results({**summary, count: 1}, {"testNodes": []})

    def test_missing_or_wrong_group_is_rejected(self) -> None:
        for groups in [[], ["group.other"]]:
            with self.assertRaisesRegex(ValueError, "App Group"):
                self.module.verify_group({"com.apple.security.application-groups": groups})
        self.module.verify_group({"com.apple.security.application-groups": ["group.com.lingxi.shared"]})

    def test_launch_chain_refuses_new_plugins_and_build_scripts(self) -> None:
        self.module.verify_launch_chain("PBXSourcesBuildPhase", ".target(name: \"local\")")
        for project, package in [("PBXShellScriptBuildPhase", ""), ("PBXBuildRule", ""),
                                 ("", ".plugin(name: \"build\")"), ("", ".package(url: \"https://example\")")]:
            with self.assertRaisesRegex(ValueError, "launch chain"):
                self.module.verify_launch_chain(project, package)


if __name__ == '__main__':
    unittest.main(verbosity=2)
