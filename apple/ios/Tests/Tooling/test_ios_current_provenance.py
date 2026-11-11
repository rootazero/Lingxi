"""Current receipt flow tests. Fake build/tool processes are NOT compiler evidence."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[2] / "Scripts"


class CurrentProvenanceTests(unittest.TestCase):
    def setUp(self) -> None:
        helper = SCRIPTS / "ios_current_provenance.py"
        self.assertTrue(helper.is_file(), "current-build receipt owner is missing")
        spec = importlib.util.spec_from_file_location("current_provenance", helper)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.temp = tempfile.TemporaryDirectory(prefix="ios-current-receipt-")
        self.addCleanup(self.temp.cleanup)
        self.root = (Path(self.temp.name) / "workspace with spaces").resolve()
        scripts = self.root / "apple/ios/Scripts"
        shutil.copytree(SCRIPTS, scripts)
        for name, data in {
            ".gitignore": "apple/ios/.build/\ncore/target/\ncore/data/out/\n",
            "Cargo.toml": "[workspace]\n", "Cargo.lock": "# fixture\n",
            ".cargo/config.toml": "[build]\n", "rust-toolchain.toml": "# pinned\n",
            "core/crates/ffi/src/lib.rs": "// tracked source\n",
        }.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(data)
        subprocess.run(["git", "init", "-q", self.root], check=True, capture_output=True)
        subprocess.run(["git", "add", "."], cwd=self.root, check=True, capture_output=True)
        # Resources intentionally ignored by Git still belong to the separate canonical input set.
        self.resources = self.module.RESOURCES.complete_sources(self.root, self.root / "core/data/out")
        for path in self.resources.values():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("fixture resource\n")
        self.receipt = self.root / "apple/ios/.build/receipt.json"
        self.wrapper = scripts / "cargo-guarded.sh"
        self.wrapper.write_text(
            f"#!{sys.executable}\n"
            "import pathlib,sys\n"
            "a=sys.argv[1:]\n"
            "assert a[:2] == ['cargo','build'] and '--locked' in a and '--offline' in a\n"
            "d=pathlib.Path(a[a.index('--target-dir')+1]); t=a[a.index('--target')+1]\n"
            "p=d/t/'release/libffi.a'; p.parent.mkdir(parents=True,exist_ok=True)\n"
            "p.write_bytes(('fresh '+t).encode())\n")
        self.wrapper.chmod(0o755)
        self.bad_arch = False
        self.bad_platform = False
        self.tool_patch = patch.object(self.module, "output", side_effect=self.tool)
        self.tool_patch.start()
        self.addCleanup(self.tool_patch.stop)
        self.native_patch = patch.object(self.module.RESOURCES, "validate_native")
        self.native_patch.start()
        self.addCleanup(self.native_patch.stop)

    def tool(self, root: Path, *args: str) -> str:
        if args == ("git", "rev-parse", "HEAD"):
            return "0" * 40 + "\n"
        if args == ("rustc", "-vV"):
            return "rustc fixture\nhost: aarch64-apple-darwin\n"
        if args == ("rustup", "target", "list", "--installed"):
            return "aarch64-apple-darwin\naarch64-apple-ios\naarch64-apple-ios-sim\n"
        if args[:3] == ("xcrun", "lipo", "-archs"):
            return "x86_64\n" if self.bad_arch else "arm64\n"
        if args[:3] == ("xcrun", "otool", "-l"):
            target = str(args[-1])
            platform = 7 if "ios-sim" in target or "simulator" in target else 2 if "apple-ios" in target or "device" in target else 1
            return f"cmd LC_BUILD_VERSION\n platform {platform}\n" + ("cmd LC_BUILD_VERSION\n platform 2\n" if self.bad_platform else "")
        if args[0] in {"xcrun", "xcodebuild"}:
            return "fixture toolchain\n"
        return subprocess.check_output(args, cwd=root, text=True, stderr=subprocess.STDOUT)

    def build(self) -> dict:
        self.module.build(self.root, self.receipt)
        return json.loads(self.receipt.read_text())

    def verify(self, value: dict) -> None:
        self.receipt.write_text(json.dumps(value))
        self.module.verify(self.root, self.receipt)

    def test_build_owns_fresh_three_target_receipt_and_preserves_previous_archives(self) -> None:
        old = self.root / "core/target/release/libffi.a"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"historical archive")
        value = self.build()
        self.module.verify(self.root, self.receipt)
        self.assertEqual(set(value["artifacts"]), {"native", "device", "simulator"})
        self.assertEqual(value["before"], value["after"])
        self.assertEqual(len(value["commands"]), 3)
        for command in value["commands"]:
            self.assertEqual(command["exit"], 0)
            self.assertEqual(command["argv"][0], str(self.wrapper))
            self.assertIn("--locked", command["argv"])
            self.assertIn("--offline", command["argv"])
        self.assertEqual((self.root / value["previousArtifacts"]["native"]["path"]).read_bytes(), b"historical archive")
        self.assertNotEqual(old.read_bytes(), b"historical archive")
        self.assertTrue((self.root / value["runDirectory"] / "target").is_dir())
        with self.assertRaises((ValueError, FileExistsError)):
            self.module.build(self.root, self.receipt)

    def test_exact_receipt_fields_and_artifact_sets(self) -> None:
        original = self.build()
        mutations = []
        for key in original:
            value = copy.deepcopy(original)
            del value[key]
            mutations.append(value)
        for container in [(), ("before",), ("artifacts",), ("artifacts", "native"), ("commands", 0), ("previousArtifacts",)]:
            value = copy.deepcopy(original)
            node = value
            for key in container:
                node = node[key]
            node["foreign"] = "unreviewed"
            mutations.append(value)
        value = copy.deepcopy(original)
        del value["artifacts"]["simulator"]
        mutations.append(value)
        for value in mutations:
            with self.subTest(keys=list(value)):
                with self.assertRaises(ValueError):
                    self.verify(value)

    def test_tracked_untracked_deleted_and_script_input_drift(self) -> None:
        untracked = self.root / "core/crates/ffi/src/new.rs"
        untracked.write_text("// untracked before\n")
        original = self.build()
        for path in [self.root / "core/crates/ffi/src/lib.rs", untracked,
                     self.root / ".cargo/config.toml", self.wrapper]:
            with self.subTest(path=path):
                data = path.read_bytes()
                path.write_bytes(data + b"changed\n")
                with self.assertRaisesRegex(ValueError, "input|snapshot"):
                    self.verify(original)
                path.write_bytes(data)
        added = self.root / "core/new-input.rs"
        added.write_text("new\n")
        with self.assertRaises(ValueError):
            self.verify(original)
        added.unlink()
        source = self.root / "core/crates/ffi/src/lib.rs"
        source.unlink()
        with self.assertRaisesRegex(ValueError, "missing|regular|input"):
            self.verify(original)

    def test_generated_target_is_not_source_but_resource_data_notice_license_are(self) -> None:
        original = self.build()
        (self.root / "core/target/ignored.rs").write_text("generated\n")
        self.verify(original)
        for name in ["base.lx", "NOTICE-base.txt", "LICENSE-esdb.txt"]:
            path = self.resources[name]
            data = path.read_bytes()
            path.write_bytes(data + b"drift")
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "input|snapshot|resource"):
                self.verify(original)
            path.write_bytes(data)

    def test_archive_bytes_missing_and_foreign_paths_are_rejected(self) -> None:
        original = self.build()
        for role in original["artifacts"]:
            path = self.root / original["artifacts"][role]["path"]
            data = path.read_bytes()
            path.write_bytes(data + b"stale")
            with self.assertRaises(ValueError):
                self.verify(original)
            path.unlink()
            with self.assertRaises((ValueError, FileNotFoundError)):
                self.verify(original)
            path.write_bytes(data)
        for field in ["path", "freshPath"]:
            value = copy.deepcopy(original)
            value["artifacts"]["device"][field] = "/tmp/arbitrary/libffi.a"
            with self.assertRaises(ValueError):
                self.verify(value)
        for directory in ["/tmp/foreign-build", "apple/ios/.build/../foreign"]:
            value = copy.deepcopy(original)
            value["runDirectory"] = directory
            with self.assertRaises(ValueError):
                self.verify(value)

    def test_wrong_architecture_and_mixed_platform_are_rejected(self) -> None:
        original = self.build()
        self.bad_arch = True
        with self.assertRaisesRegex(ValueError, "architecture"):
            self.verify(original)
        self.bad_arch = False
        self.bad_platform = True
        with self.assertRaisesRegex(ValueError, "platform"):
            self.verify(original)

    def test_legacy_native_and_arm64_device_load_commands_are_valid_not_simulator(self) -> None:
        path = self.root / "fake.a"
        path.write_bytes(b"archive framing is supplied by the fake Mach-O tool")
        for target, command in [("aarch64-apple-ios", "LC_VERSION_MIN_IPHONEOS"),
                                ("aarch64-apple-darwin", "LC_VERSION_MIN_MACOSX")]:
            tool = self.tool
            with self.subTest(target=target), patch.object(
                    self.module, "output", side_effect=lambda root, *args: f"cmd {command}\n" if args[:3] == ("xcrun", "otool", "-l") else tool(root, *args)):
                try:
                    actual = self.module.archive(self.root, "fake.a", target)
                except ValueError as error:
                    self.fail(f"valid compiler legacy encoding rejected: {error}")
                self.assertEqual(actual["platform"], 2 if target.endswith("-ios") else 1)
                with self.assertRaisesRegex(ValueError, "platform"):
                    self.module.archive(self.root, "fake.a", "aarch64-apple-ios-sim")
        for load in ["cmd LC_VERSION_MIN_IPHONEOS\ncmd LC_BUILD_VERSION\n platform 7\n",
                     "cmd LC_VERSION_MIN_IPHONEOS\ncmd LC_VERSION_MIN_MACOSX\n",
                     "cmd LC_VERSION_MIN_TVOS\n", ""]:
            with self.subTest(load=load), patch.object(
                    self.module, "output", side_effect=lambda root, *args: load if args[:3] == ("xcrun", "otool", "-l") else tool(root, *args)):
                with self.assertRaisesRegex(ValueError, "platform"):
                    self.module.archive(self.root, "fake.a", "aarch64-apple-ios")

    def test_no_receipt_on_build_failure_or_guard_refusal(self) -> None:
        for code in [1, 42]:
            with self.subTest(code=code):
                self.wrapper.write_text(f"#!/bin/sh\nexit {code}\n")
                with self.assertRaises((ValueError, subprocess.CalledProcessError)):
                    self.module.build(self.root, self.receipt)
                self.assertFalse(self.receipt.exists())
                attempts = list((self.root / "apple/ios/.build").glob("current-rust-*/attempt.json"))
                attempt = json.loads(max(attempts, key=lambda p: p.stat().st_mtime_ns).read_text())
                self.assertEqual(attempt["commands"][-1]["exit"], code)

    def test_no_receipt_or_replacement_on_build_input_drift(self) -> None:
        with self.wrapper.open("a") as file:
            file.write("p=pathlib.Path('core/crates/ffi/src/lib.rs'); p.write_text('drift during build')\n")
        with self.assertRaisesRegex(ValueError, "input|snapshot"):
            self.module.build(self.root, self.receipt)
        self.assertFalse(self.receipt.exists())
        self.assertFalse((self.root / "core/target/release/libffi.a").exists())

    def test_no_receipt_on_wrong_platform_or_uninstalled_target(self) -> None:
        self.bad_platform = True
        with self.assertRaisesRegex(ValueError, "platform"):
            self.module.build(self.root, self.receipt)
        self.assertFalse(self.receipt.exists())
        self.bad_platform = False
        old_tool = self.tool
        with patch.object(self.module, "output", side_effect=lambda root, *args: "" if args[0] == "rustup" else old_tool(root, *args)):
            with self.assertRaisesRegex(ValueError, "installed|target"):
                self.module.build(self.root, self.receipt)
        self.assertFalse(self.receipt.exists())

    def test_symlinked_source_and_artifact_parents_are_rejected(self) -> None:
        original = self.build()
        path = self.root / "core/crates/ffi/src/new.rs"
        path.symlink_to(self.root / "Cargo.toml")
        with self.assertRaisesRegex(ValueError, "symlink|regular"):
            self.verify(original)
        path.unlink()
        release = self.root / "core/target/aarch64-apple-ios/release"
        moved = release.with_name("moved")
        release.rename(moved)
        release.symlink_to(moved, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink|path"):
            self.verify(original)

    def test_build_wrapper_consumes_verified_receipt_without_rebuilding(self) -> None:
        scripts = self.root / "apple/ios/Scripts"
        events = self.root / "wrapper-events"
        for name in ["cargo-guarded.sh", "build-rust-ios.sh"]:
            (scripts / name).write_text("#!/bin/sh\nexit 99\n")
        (scripts / "check-ios-inputs.py").write_text(
            'import sys\nfrom pathlib import Path\n'
            f'p=Path({str(events)!r})\n'
            'with p.open("a") as f: f.write(" ".join(sys.argv[1:])+"\\n")\n')
        (scripts / "prepare-ios-resources.sh").write_text("#!/bin/sh\nexit 0\n")
        tools = self.root / "tools"
        tools.mkdir()
        tool = tools / "xcodebuild"
        tool.write_text("#!/bin/sh\nexit 0\n")
        tool.chmod(0o755)
        result = subprocess.run(["bash", scripts / "build-ios.sh", "--simulator", "--current-receipt", self.receipt],
                                env={**os.environ, "PATH": f"{tools}:{os.environ['PATH']}"},
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = events.read_text().splitlines()
        self.assertEqual(calls[0], "prerequisites --current-receipt " + str(self.receipt))
        self.assertEqual(calls[-1], calls[0])
        self.assertTrue(any(c.startswith("bundle /") for c in calls))

    def test_current_archive_rejects_link_overrides_before_side_effects(self) -> None:
        scripts = self.root / "apple/ios/Scripts"
        events = self.root / "archive-events"
        (scripts / "check-ios-inputs.py").write_text(
            'import sys\nfrom pathlib import Path\n'
            f'p=Path({str(events)!r})\n'
            'with p.open("a") as f: f.write("check " + " ".join(sys.argv[1:])+"\\n")\n')
        for name in ["cargo-guarded.sh", "build-rust-ios.sh"]:
            (scripts / name).write_text("#!/bin/sh\nexit 99\n")
        (scripts / "prepare-ios-resources.sh").write_text("#!/bin/sh\nexit 0\n")
        tools = self.root / "tools"
        tools.mkdir()
        tool = tools / "xcodebuild"
        tool.write_text(
            f"#!{sys.executable}\nimport pathlib,sys\n"
            f"p=pathlib.Path({str(events)!r})\n"
            'with p.open("a") as f: f.write("xcode " + " ".join(sys.argv[1:])+"\\n")\n')
        tool.chmod(0o755)
        command = ["bash", str(scripts / "build-ios.sh"), "--archive",
                   "--current-receipt", str(self.receipt), "--signing-identity", "fixture",
                   "--team-id", "fixture", "--"]
        environment = {**os.environ, "PATH": f"{tools}:{os.environ['PATH']}"}
        for arguments in [["OTHER_LDFLAGS=/tmp/old/libffi.a"], ["-xcconfig", "/tmp/foreign.xcconfig"],
                          ["LINGXI_IOS_FFI_ARCHIVE=/tmp/old/libffi.a"],
                          ["PROVISIONING_PROFILE_SPECIFIER[sdk=iphoneos*]=foreign"],
                          ["CODE_SIGN_ENTITLEMENTS=foreign.plist"],
                          ["PROVISIONING_PROFILE_SPECIFIER=one", "PROVISIONING_PROFILE_SPECIFIER=two"]]:
            with self.subTest(arguments=arguments):
                events.unlink(missing_ok=True)
                result = subprocess.run([*command, *arguments], env=environment, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertIn("signing", result.stderr)
                self.assertFalse(events.exists(), "invalid options reached checking/building")
        events.unlink(missing_ok=True)
        result = subprocess.run([*command, "PROVISIONING_PROFILE_SPECIFIER=Fixture Profile"],
                                env=environment, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = events.read_text().splitlines()
        xcode = next(line for line in calls if line.startswith("xcode "))
        self.assertIn("PROVISIONING_PROFILE_SPECIFIER=Fixture Profile", xcode)
        self.assertIn("LINGXI_IOS_FFI_ARCHIVE=" + str(self.root / "core/target/aarch64-apple-ios/release/libffi.a"), xcode)
        self.assertTrue(calls[-1].startswith("check prerequisites --current-receipt "))

    def test_receipt_destination_cannot_change_inputs_or_replace_build_artifacts(self) -> None:
        build_root = self.root / "apple/ios/.build"
        for relative in ["core/current-receipt.json", "apple/ios/Scripts/receipt.json",
                         "not-ignored/receipt.json", "Cargo.toml",
                         "core/target/release/receipt.json",
                         "apple/ios/.build/current-rust-fixture/receipt.json"]:
            with self.subTest(relative=relative):
                with self.assertRaisesRegex(ValueError, "receipt"):
                    self.module.build(self.root, self.root / relative)
                self.assertFalse(build_root.exists(), "destination must fail before a build run is created")
        value = self.build()
        self.module.verify(self.root, self.receipt)
        self.assertNotIn("apple/ios/.build/receipt.json", value["before"]["inputs"])

    def test_verifier_cli_explicit_route_keeps_default_historical_selection(self) -> None:
        scripts = self.root / "apple/ios/Scripts"
        marker = self.root / "current-selection"
        (scripts / "ios_current_provenance.py").write_text(
            'from pathlib import Path\n'
            f'def verify(root,receipt): Path({str(marker)!r}).write_text(str(receipt))\n')
        # A fake helper proves dispatch only. Source audit still runs and fails on missing project.
        result = subprocess.run([sys.executable, "-I", scripts / "check-ios-inputs.py", "prerequisites",
                                 "--current-receipt", self.receipt], text=True, capture_output=True)
        self.assertTrue(marker.exists(), result.stderr)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("project.pbxproj", result.stderr)
        marker.unlink()
        result = subprocess.run([sys.executable, "-I", scripts / "check-ios-inputs.py", "prerequisites"],
                                text=True, capture_output=True)
        self.assertFalse(marker.exists())
        self.assertIn("inputs.json", result.stderr)

    def test_command_status_and_duplicate_json_keys_are_rejected(self) -> None:
        original = self.build()
        for field, value in [("exit", 42), ("argv", ["cargo", "build"])]:
            modified = copy.deepcopy(original)
            modified["commands"][0][field] = value
            with self.assertRaises(ValueError):
                self.verify(modified)
        self.receipt.write_text('{"schema":1,"schema":1}')
        with self.assertRaises(ValueError):
            self.module.verify(self.root, self.receipt)


if __name__ == "__main__":
    unittest.main(verbosity=2)
