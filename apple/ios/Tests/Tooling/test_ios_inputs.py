"""Boundary tests for provenance/metadata auditing; no toolchain subprocesses."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[4]
TEMP = ROOT / ".build/task8-f7"

SCRIPT = Path(__file__).resolve().parents[2] / "Scripts/check-ios-inputs.py"


class IOSInputsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.assertTrue(SCRIPT.is_file(), "missing owning prerequisite auditor")
        spec = importlib.util.spec_from_file_location("ios_inputs", SCRIPT)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        TEMP.mkdir(parents=True, exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(dir=TEMP)
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def fixture(self) -> Path:
        for relative in [
            "apple/ios/Package.swift", "apple/shared/Package.swift",
            "apple/ios/LingxiIOS.xcodeproj/project.pbxproj",
            "apple/ios/LingxiIOS.entitlements",
            "apple/macos/Sources/HostSupport/AsciiStructureContext.swift",
        ]:
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, destination)
        for relative in ["apple/ios/Sources", "apple/ios/LingxiApp",
                         "apple/ios/LingxiKeyboard", "apple/shared/Sources"]:
            shutil.copytree(ROOT / relative, self.root / relative,
                            ignore=shutil.ignore_patterns("Assets.xcassets"))
        return self.root

    def launch(self, root: Path) -> object:
        with patch.object(self.module, "ROOT", root):
            return self.module.verify_launch_chain(
                (root / "apple/ios/LingxiIOS.xcodeproj/project.pbxproj").read_text(),
                (root / "apple/ios/Package.swift").read_text(),
            )

    def project(self, root: Path) -> dict:
        import subprocess
        return json.loads(subprocess.check_output([
            "plutil", "-convert", "json", "-o", "-",
            str(root / "apple/ios/LingxiIOS.xcodeproj/project.pbxproj"),
        ], text=True))

    def write_project(self, root: Path, project: dict) -> None:
        (root / "apple/ios/LingxiIOS.xcodeproj/project.pbxproj").write_bytes(
            plistlib.dumps(project))

    def test_missing_or_changed_artifact_is_not_admitted(self) -> None:
        with tempfile.TemporaryDirectory(dir=TEMP) as d:
            root = Path(d)
            with self.assertRaisesRegex(ValueError, "missing"):
                self.module.verify_files(root, {"sample.lx": "0" * 64})
            (root / "sample.lx").write_bytes(b"not the admitted dictionary")
            with self.assertRaisesRegex(ValueError, "SHA256"):
                self.module.verify_files(root, {"sample.lx": "0" * 64})

    def test_isolated_checker_loads_its_own_helper(self) -> None:
        result = subprocess.run([sys.executable, "-I", SCRIPT, "bundle", self.root / "missing.app"],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("iOS gate prerequisite/audit FAILED:", result.stderr)
        self.assertIn("LingxiKeyboard.appex/Info.plist", result.stderr)

    def test_archive_wrapper_does_not_report_success_for_missing_resources(self) -> None:
        stage, source, _, _ = self.resource_fixture()
        scripts = stage.parent
        wrapper = scripts / "build-ios.sh"
        for name in ["build-ios.sh", "check-ios-inputs.py"]:
            shutil.copyfile(SCRIPT.parent / name, scripts / name)
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        for path in [stage, scripts / "cargo-guarded.sh", scripts / "build-rust-ios.sh",
                     bin_dir / "xcodebuild", bin_dir / "codesign"]:
            path.write_text("#!/bin/sh\nexit 0\n")
            path.chmod(0o755)
        archive = self.root / "Test.xcarchive"
        app = archive / "Products/Applications/Lingxi.app"
        extension = app / "PlugIns/LingxiKeyboard.appex"
        extension.mkdir(parents=True)
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "fixture"}))
        (extension / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "fixture.keyboard",
            "NSExtension": {"NSExtensionPointIdentifier": "com.apple.keyboard-service"},
        }))
        result = subprocess.run(["bash", wrapper, "--archive", "--signing-identity", "fixture",
                                 "--team-id", "fixture", "--archive-path", archive,
                                 "--full-dictionaries", source], capture_output=True, text=True,
                                env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}"})
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("signed archive build PASS", result.stdout)
        self.assertIn("dictionary-manifest.json", result.stderr)

    def resource_fixture(self) -> tuple[Path, Path, Path, dict[str, Path]]:
        scripts = self.root / "apple/ios/Scripts"
        scripts.mkdir(parents=True)
        for name in ["prepare-ios-resources.sh", "ios_dictionary_resources.py"]:
            shutil.copyfile(SCRIPT.parent / name, scripts / name)
        data = self.root / "core/data"
        # Build a framing fixture, not a Rust-loadable dictionary; native tests use sample.lx.
        header = bytes.fromhex("4c494e47584900000100010001000000") + bytes(16)
        dictionary = header + b"META" + bytes(4) + (56).to_bytes(8, "little") + (1).to_bytes(8, "little") + b"x"
        contents = {
            "data/out/base.lx": dictionary,
            "data/out/domain.lx": dictionary,
            "data/out/NOTICE-base.txt": b"base notice\n",
            "data/out/NOTICE-domain.txt": b"domain notice\n",
            "data/out/english-words.tsv": (b"# lingxi-english-resource-v2 key display frequency_milli "
                                          b"frequency_source provenance categories\nhello\thello\t-\trank-fallback\tesdb\tesdb-60\n"),
            "data/out/emoji-annotations.tsv": "# lingxi-emoji-resource-v1 word emoji\nok\t👌\n".encode(),
            "data/out/NOTICE-emoji.txt": b"emoji notice\n",
            "data/levels/levels-en.tsv": b"A1\thello\n",
            "data/levels/NOTICE-levels-en.txt": b"levels notice\n",
            **{f"assets/licenses/{source}/LICENSE": f"{source} license\n".encode()
               for source in ["esdb", "cspell-software-terms", "typos"]},
        }
        sources = {}
        for relative, payload in contents.items():
            path = self.root / "core" / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(payload)
            name = path.name if path.name != "LICENSE" else f"LICENSE-{path.parent.name}.txt"
            sources[name] = path
        # Fake only the tool process here; the Rust CLI suite tests native acceptance.
        validator = self.root / "core/target/release/lingxi"
        validator.parent.mkdir(parents=True)
        validator.write_text("#!/bin/sh\nexit 0\n")
        validator.chmod(0o755)
        destination = scripts.parent / "LingxiKeyboard/Dictionaries"
        return scripts / "prepare-ios-resources.sh", data / "out", destination, sources

    def test_complete_admission_requires_local_validator_but_light_does_not(self) -> None:
        script, source, destination, _ = self.resource_fixture()
        (self.root / "core/target/release/lingxi").unlink()
        result = subprocess.run(["bash", script], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("cargo-guarded.sh", result.stderr)
        self.assertFalse(destination.exists())
        subprocess.run(["bash", script, "--dictionary", source / "base.lx"], check=True, capture_output=True)

    def test_validator_rejection_blocks_staging_and_live_bundle(self) -> None:
        script, source, destination, _ = self.resource_fixture()
        subprocess.run(["bash", script], check=True, capture_output=True)
        before = (destination / "dictionary-manifest.json").read_bytes()
        validator = self.root / "core/target/release/lingxi"
        validator.write_text("#!/bin/sh\nprintf 'semantic rejection: %s\\n' \"$*\" >&2\nexit 11\n")
        result = subprocess.run(["bash", script], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("semantic rejection: validate-resources --base", result.stderr)
        self.assertEqual((destination / "dictionary-manifest.json").read_bytes(), before)
        with patch.object(self.module, "ROOT", self.root):
            with self.assertRaisesRegex(ValueError, "semantic rejection: validate-resources --base"):
                self.module.verify_complete_dictionary(destination, source)

    def test_staging_publishes_exact_set_and_light_mode_clears_it(self) -> None:
        script, source, destination, sources = self.resource_fixture()
        subprocess.run(["bash", script], check=True, capture_output=True)
        manifest = json.loads((destination / "dictionary-manifest.json").read_text())
        self.assertTrue(manifest["complete"])
        self.assertEqual(manifest["source"], "core/data/out")
        self.assertEqual(set(manifest["files"]), set(sources))
        for name, path in sources.items():
            data = path.read_bytes()
            self.assertEqual((destination / name).read_bytes(), data)
            self.assertEqual(manifest["files"][name], {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
        subprocess.run(["bash", script, "--dictionary", source / "base.lx"], check=True, capture_output=True)
        self.assertEqual({p.name for p in destination.iterdir()}, {"dictionary-manifest.json", "lingxi_dictionary.lx"})
        self.assertFalse(json.loads((destination / "dictionary-manifest.json").read_text())["complete"])

    def test_staging_rejects_bad_input_before_replacing_files(self) -> None:
        script, _, destination, sources = self.resource_fixture()
        subprocess.run(["bash", script], check=True, capture_output=True)
        before = {p.name: p.read_bytes() for p in destination.iterdir()}
        for name, data in [("LICENSE-typos.txt", None), ("NOTICE-emoji.txt", b""),
                           ("base.lx", b""), ("english-words.tsv", b""),
                           ("emoji-annotations.tsv", b""), ("levels-en.tsv", b"D1\tword\n")]:
            with self.subTest(name=name):
                path = sources[name]
                original = path.read_bytes()
                if data is None:
                    path.unlink()
                else:
                    path.write_bytes(data)
                result = subprocess.run(["bash", script], capture_output=True)
                self.assertNotEqual(result.returncode, 0, result.stdout.decode())
                self.assertIn(path.name, result.stderr.decode())
                self.assertEqual({p.name: p.read_bytes() for p in destination.iterdir()}, before)
                path.write_bytes(original)

    def test_live_bundle_resource_gate_rejects_drift(self) -> None:
        script, source, destination, _ = self.resource_fixture()
        subprocess.run(["bash", script], check=True, capture_output=True)
        manifest_path = destination / "dictionary-manifest.json"
        original = json.loads(manifest_path.read_text())
        with patch.object(self.module, "ROOT", self.root):
            self.module.verify_complete_dictionary(destination, source)
            for field, value in [("bytes", -1), ("sha256", "0" * 64)]:
                manifest = json.loads(json.dumps(original))
                manifest["files"].setdefault("levels-en.tsv", {})[field] = value
                manifest_path.write_text(json.dumps(manifest))
                with self.assertRaises(ValueError):
                    self.module.verify_complete_dictionary(destination, source)
            manifest_path.write_text(json.dumps(original))
            path = destination / "NOTICE-emoji.txt"
            path.write_text("noncanonical notice\n")
            manifest = json.loads(json.dumps(original))
            manifest["files"][path.name] = {"bytes": path.stat().st_size,
                                            "sha256": hashlib.sha256(path.read_bytes()).hexdigest()}
            manifest_path.write_text(json.dumps(manifest))
            with self.assertRaisesRegex(ValueError, "differs from shared source"):
                self.module.verify_complete_dictionary(destination, source)

    def test_native_archive_platform_is_rejected_for_simulator(self) -> None:
        with self.assertRaisesRegex(ValueError, "platform"):
            self.module.verify_platform("platform 1\nminos 14.0", simulator=True)
        self.module.verify_platform("platform 7\nminos 14.0", simulator=True)
        self.module.verify_platform("cmd LC_VERSION_MIN_IPHONEOS\nversion 10.0", simulator=False)

    def test_forbidden_symbols_fail_but_plain_local_engine_is_allowed(self) -> None:
        self.module.verify_symbols("_lx_host_create\n_UIKit_UIView")
        for symbol in ["_SecItemAdd", "_OBJC_CLASS_$_NSURLSession", "_AVAudioRecorder", "_UIPasteboard"]:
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

    def test_approved_local_shared_and_actual_app_voice_provider_source_pass(self) -> None:
        root = self.fixture()
        try:
            self.launch(root)
            self.module.source_audit(root)
        except ValueError as error:
            self.fail(f"approved local shared/App voice/provider rejected: {error}")

    def test_launch_chain_refuses_foreign_packages_and_nested_plugins(self) -> None:
        root = self.fixture()
        for relative, extra in [
            ("apple/ios/Package.swift", '.package(url: "https://example.invalid/pkg")'),
            ("apple/ios/Package.swift", '.package(path: "../foreign")'),
            ("apple/ios/Package.swift", '.package(path: "/tmp/shared")'),
            ("apple/shared/Package.swift", '.package(url: "https://example.invalid/nested")'),
            ("apple/shared/Package.swift", '.package(path: "../other")'),
            ("apple/shared/Package.swift", '.plugin(name: "run")'),
            ("apple/shared/Package.swift", 'Process().run()'),
        ]:
            with self.subTest(relative=relative, extra=extra):
                path = root / relative
                original = path.read_text()
                path.write_text(original + "\n" + extra)
                with self.assertRaisesRegex(ValueError, "launch chain"):
                    self.launch(root)
                path.write_text(original)
        path = root / "apple/ios/Package.swift"
        original = path.read_text()
        for dependency in ['.package(path: "../foreign")',
                           '.package(url: "https://example.invalid/pkg")']:
            path.write_text(original.replace('.package(path: "../shared")', dependency))
            with self.assertRaisesRegex(ValueError, "launch chain"):
                self.launch(root)
        path.write_text(original)
        shared = root / "apple/shared/Package.swift"
        original = shared.read_text()
        for extra in ['dependencies: [.package(path: "../other")],',
                      'dependencies: [.package(url: "https://example.invalid")],',
                      'plugins: [.plugin(name: "bad")],']:
            shared.write_text(original.replace('targets: [', extra + '\n targets: [', 1))
            with self.assertRaisesRegex(ValueError, "launch chain"):
                self.launch(root)

    def test_xcode_unreviewed_launch_and_package_references_fail(self) -> None:
        root = self.fixture()
        original = self.project(root)
        for entry in [
            {"isa": "PBXShellScriptBuildPhase", "shellScript": "true"},
            {"isa": "PBXBuildRule", "script": "true"},
            {"isa": "XCRemoteSwiftPackageReference", "repositoryURL": "https://example.invalid"},
            {"isa": "XCLocalSwiftPackageReference", "relativePath": "../foreign"},
            {"isa": "XCSwiftPackageProductDependency", "productName": "Foreign"},
            {"isa": "PBXFileReference", "path": "Security.framework"},
        ]:
            with self.subTest(entry=entry):
                project = {**original, "objects": {**original["objects"], "FOREIGN": entry}}
                self.write_project(root, project)
                with self.assertRaisesRegex(ValueError, "launch chain|forbidden"):
                    self.launch(root)

    def test_keyboard_cannot_reach_voice_through_package_or_native_edges(self) -> None:
        root = self.fixture()
        package = root / "apple/ios/Package.swift"
        original = package.read_text()
        package.write_text(original.replace(
            'name: "LingxiIOSLayout",\n            dependencies: ["LingxiIOSShared"]',
            'name: "LingxiIOSLayout",\n            dependencies: ["LingxiIOSShared", "LingxiIOSVoice"]'))
        with self.assertRaisesRegex(ValueError, "keyboard"):
            self.module.source_audit(root)
        package.write_text(original)
        project = self.project(root)
        objects = project["objects"]
        keyboard = next(v for v in objects.values() if v.get("name") == "LingxiKeyboard"
                        and v.get("isa") == "PBXNativeTarget")
        voice = next(k for k, v in objects.items() if v.get("productName") == "LingxiIOSVoice")
        keyboard["packageProductDependencies"].append(voice)
        self.write_project(root, project)
        with self.assertRaisesRegex(ValueError, "keyboard"):
            self.module.source_audit(root)

    def test_recording_is_denied_in_keyboard_and_transitive_pure_sources(self) -> None:
        root = self.fixture()
        for relative in ["apple/ios/LingxiKeyboard/KeyboardSession.swift",
                         "apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift",
                         "apple/shared/Sources/LingxiVoiceContracts/Forbidden.swift"]:
            path = root / relative
            original = path.read_text() if path.exists() else ""
            for symbol in ["AVAudioEngine()", "import Speech", "SpeechAnalyzer.self",
                           "import AVFAudio", "AudioQueueNewInput()"]:
                path.write_text(original + "\n" + symbol)
                with self.assertRaisesRegex(ValueError, "forbidden"):
                    self.module.source_audit(root)
            path.write_text(original)

    def test_network_is_denied_outside_actual_provider_owner(self) -> None:
        root = self.fixture()
        for relative in ["apple/shared/Sources/LingxiAIShared/Rogue.swift",
                         "apple/ios/Sources/LingxiIOSAI/Rogue.swift",
                         "apple/ios/Sources/LingxiIOSRustBridge/Rogue.swift",
                         "apple/ios/LingxiApp/Rogue.swift",
                         "core/rogue.rs"]:
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            for symbol in ["URLSession.shared", "NSURLConnection()", "import Network", "std::net::TcpStream"]:
                path.write_text(symbol)
                with self.assertRaisesRegex(ValueError, "forbidden"):
                    self.module.source_audit(root)
            path.unlink()

    def test_credentials_and_clipboard_stay_banned_even_in_approved_owners(self) -> None:
        root = self.fixture()
        for relative in ["apple/ios/Sources/LingxiIOSAI/IOSBoundedURLSessionTransport.swift",
                         "apple/ios/Sources/LingxiIOSVoice/IOSVoiceAdapters.swift",
                         "apple/shared/Sources/LingxiAIShared/OfficialCloudProvider.swift"]:
            path = root / relative
            original = path.read_text()
            for symbol in ["import Security", "SecItemAdd()", "Keychain()",
                           "SecRequestSharedWebCredential()", "URLCredentialStorage.shared", "URLCredentialStorage()",
                           "UIPasteboard.general.string"]:
                path.write_text(original + "\n" + symbol)
                with self.assertRaisesRegex(ValueError, "forbidden"):
                    self.module.source_audit(root)
            path.write_text(original)

    def test_capability_symbols_are_target_aware_without_banning_pure_contract_names(self) -> None:
        self.module.verify_symbols("LanguageModelProvider OfficialCloudProvider")
        self.module.verify_symbols("_AVAudioEngine Speech.framework", recording=True)
        self.module.verify_symbols("_OBJC_CLASS_$_NSURLSession", network=True)
        for symbol in ["Security.framework", "_SecItemCopyMatching", "_UIPasteboard"]:
            with self.assertRaisesRegex(ValueError, "forbidden"):
                self.module.verify_symbols(symbol, recording=True, network=True)
        for symbol in ["AVFAudio.framework", "Speech.framework", "_AVAudioSession"]:
            with self.assertRaisesRegex(ValueError, "forbidden"):
                self.module.verify_symbols(symbol, network=True)

    def test_binary_walk_checks_debug_dylib_and_transitive_framework(self) -> None:
        app = self.root / "Lingxi.app"
        extension = app / "PlugIns/LingxiKeyboard.appex"
        extension.mkdir(parents=True)
        main = extension / "LingxiKeyboard"
        debug = extension / "LingxiKeyboard.debug.dylib"
        product = "LingxiIOSShared_-ABCDEF123_PackageProduct"
        library = app / f"Frameworks/{product}.framework/{product}"
        library.parent.mkdir(parents=True)
        for path in [main, debug, library]:
            path.touch()
        terminal = "/System/Library/Frameworks/Speech.framework/Speech"
        def tool(*args: str) -> str:
            if args[1:3] == ("otool", "-l"):
                return "cmd LC_RPATH\n path @loader_path (offset 12)\ncmd LC_RPATH\n path @executable_path/../../Frameworks (offset 12)\n"
            if args[1:3] == ("otool", "-L"):
                imports = {main: "@rpath/LingxiKeyboard.debug.dylib",
                           debug: f"@rpath/{product}.framework/{product}",
                           library: terminal}
                return str(args[-1]) + ":\n\t" + imports[Path(args[-1])] + " (compatibility version 1.0.0)\n"
            return ""
        with patch.object(self.module, "output", side_effect=tool):
            with self.assertRaisesRegex(ValueError, "forbidden"):
                self.module.verify_binary(main, app, network=True)
            with self.assertRaisesRegex(ValueError, "forbidden"):
                self.module.verify_binary(main, app, network=True, recording=True)
            terminal = "/System/Library/Frameworks/CFNetwork.framework/CFNetwork"
            with self.assertRaisesRegex(ValueError, "forbidden"):
                self.module.verify_binary(main, app, network=True, recording=True)
            terminal = "/System/Library/Frameworks/Foundation.framework/Foundation"
            self.module.verify_binary(main, app, network=True, recording=True)
        library.unlink()
        with patch.object(self.module, "output", side_effect=tool):
            with self.assertRaisesRegex(ValueError, "unresolved"):
                self.module.verify_binary(main, app, network=True)

    def test_raw_corpora_build_outputs_and_corpus_environment_are_not_product_sources(self) -> None:
        root = self.fixture()
        for relative in ["core/data/raw", "core/target", "core/tools/corpus/.venv"]:
            directory = root / relative
            directory.mkdir(parents=True)
            (directory / "upstream.cpp").write_text("std::net::TcpStream")
            (directory / "python").symlink_to("missing-developer-interpreter")
        try:
            self.module.source_audit(root)
        except ValueError as error:
            self.fail(f"non-product corpus/cache/environment rejected: {error}")

    def test_core_product_sources_still_reject_symlinks_and_network_capabilities(self) -> None:
        root = self.fixture()
        directory = root / "core/crates/engine/src"
        directory.mkdir(parents=True)
        source = directory / "hidden.rs"
        source.symlink_to("missing-source.rs")
        with self.assertRaisesRegex(ValueError, "symlink"):
            self.module.source_audit(root)
        source.unlink()
        source.write_text("std::net::TcpStream")
        with self.assertRaisesRegex(ValueError, "forbidden"):
            self.module.source_audit(root)

    def test_source_and_shared_package_symlinks_do_not_hide_foreign_inputs(self) -> None:
        root = self.fixture()
        foreign = self.root / "foreign"
        foreign.mkdir()
        (foreign / "Hidden.swift").write_text("URLSession.shared")
        (root / "apple/ios/Sources/LingxiIOSShared/hidden").symlink_to(foreign, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink|foreign"):
            self.module.source_audit(root)

    def test_xcode_foreign_source_framework_config_and_flags_are_denied(self) -> None:
        root = self.fixture()
        original = self.project(root)
        for entry in [
            {"isa": "PBXBuildFile", "fileRef": "foreign-framework"},
            {"isa": "XCBuildConfiguration", "buildSettings": {"SWIFT_EXEC": "/tmp/foreign"}},
            {"isa": "XCBuildConfiguration", "buildSettings": {"OTHER_LDFLAGS": ["-framework", "Security"]}},
            {"isa": "XCBuildConfiguration", "buildSettings": {"FRAMEWORK_SEARCH_PATHS": ["/tmp/foreign"]}},
            {"isa": "XCBuildConfiguration", "baseConfigurationReference": "foreign", "buildSettings": {}},
        ]:
            project = {**original, "objects": {**original["objects"], "FOREIGN": entry}}
            if entry["isa"] == "PBXBuildFile":
                phase_key = next(k for k, v in project["objects"].items()
                                 if v.get("isa") == "PBXFrameworksBuildPhase")
                phase = project["objects"][phase_key]
                project["objects"][phase_key] = {**phase, "files": phase["files"] + ["FOREIGN"]}
            self.write_project(root, project)
            with self.assertRaisesRegex(ValueError, "launch chain|forbidden"):
                self.launch(root)
        self.write_project(root, original)
        project = self.project(root)
        keyboard_file = next(v for v in project["objects"].values()
                             if v.get("path") == "LingxiKeyboard/KeyboardAIContext.swift")
        keyboard_file["path"] = "../foreign/Hidden.swift"
        self.write_project(root, project)
        with self.assertRaisesRegex(ValueError, "launch chain|foreign"):
            self.module.source_audit(root)

    def test_conditional_xcode_tool_and_search_overrides_are_denied(self) -> None:
        root = self.fixture()
        original = self.project(root)
        for key in ["SWIFT_EXEC[sdk=iphonesimulator*]", "CC[sdk=iphoneos*]",
                    "CXX[arch=arm64]", "MODULEMAP_FILE[sdk=iphonesimulator*]",
                    "FRAMEWORK_SEARCH_PATHS[sdk=iphonesimulator*]",
                    "HEADER_SEARCH_PATHS[arch=arm64]"]:
            with self.subTest(setting=key):
                entry = {"isa": "XCBuildConfiguration", "buildSettings": {key: "/tmp/unreviewed"}}
                project = {**original, "objects": {**original["objects"], "FOREIGN": entry}}
                self.write_project(root, project)
                with self.assertRaisesRegex(ValueError, "compiler/tool/search path override"):
                    self.launch(root)

    def test_cxx_source_and_headers_cannot_hide_clipboard_access(self) -> None:
        root = self.fixture()
        target = root / "apple/ios/Sources/CLingxiTrackA"
        for suffix in [".cpp", ".cc", ".cxx", ".C", ".hpp", ".hh", ".hxx"]:
            with self.subTest(suffix=suffix):
                source = target / ("Unreviewed" + suffix)
                source.write_text('void *clipboard() { return objc_getClass("UIPasteboard"); }')
                try:
                    with self.assertRaisesRegex(ValueError, "forbidden"):
                        self.module.source_audit(root)
                finally:
                    source.unlink()

    def test_custom_module_maps_are_not_admitted(self) -> None:
        root = self.fixture()
        path = root / "apple/ios/Sources/CLingxiTrackA/include/module.modulemap"
        path.write_text('module Extra { header "lingxi_track_a.h" export * }')
        with self.assertRaisesRegex(ValueError, "module map"):
            self.module.source_audit(root)

    def test_binary_credentials_and_network_stay_denied_on_transitive_image(self) -> None:
        app = self.root / "Lingxi.app"
        app.mkdir()
        executable = app / "Lingxi"
        executable.touch()
        for symbol, options in [
            ("_SecItemAdd", {"recording": True, "network": True}),
            ("Security.framework", {"recording": True, "network": True}),
            ("_UIPasteboard", {"recording": True, "network": True}),
            ("_OBJC_CLASS_$_NSURLSession", {}),
            ("AVFAudio.framework", {"network": True}),
        ]:
            with patch.object(self.module, "output", return_value=symbol):
                with self.assertRaisesRegex(ValueError, "forbidden"):
                    self.module.verify_binary(executable, app, **options)
        with patch.object(self.module, "output", return_value="_OBJC_CLASS_$_NSURLSession"):
            self.module.verify_binary(executable, app, network=True)

    def test_binary_unreviewed_rpath_and_debug_framework_shadow_are_rejected(self) -> None:
        app = self.root / "Lingxi.app"
        app.mkdir()
        main = app / "Lingxi"
        main.touch()
        product = "LingxiAIShared_-ABC_PackageProduct"
        suffix = f"{product}.framework/{product}"
        embedded = app / "Frameworks" / suffix
        external = app.parent / "PackageFrameworks" / suffix
        for path in [embedded, external]:
            path.parent.mkdir(parents=True)
            path.write_bytes(b"same")
        runpath = "/tmp/unreviewed"
        def tool(*args: str) -> str:
            if args[1:3] == ("otool", "-l"):
                return f"cmd LC_RPATH\n path {runpath} (offset 12)\ncmd LC_RPATH\n path @executable_path/Frameworks (offset 12)\n"
            if args[1:3] == ("otool", "-L"):
                return f"{args[-1]}:\n\t@rpath/{suffix} (compatibility version 1.0.0)\n"
            return ""
        with patch.object(self.module, "output", side_effect=tool):
            with self.assertRaisesRegex(ValueError, "rpath"):
                self.module.verify_binary(main, app, network=True)
            runpath = str(app.parent / "PackageFrameworks")
            self.module.verify_binary(main, app, network=True)
            external.write_bytes(b"different source")
            with self.assertRaisesRegex(ValueError, "ambiguous|shadow"):
                self.module.verify_binary(main, app, network=True)

    def test_malformed_or_incomplete_dictionary_remains_rejected(self) -> None:
        for data in ['{', '{"schema":1,"complete":false}', '{"schema":1,"complete":true,"files":{}}']:
            (self.root / "dictionary-manifest.json").write_text(data)
            with self.assertRaises((ValueError, KeyError)):
                self.module.verify_complete_dictionary(self.root)
        with self.assertRaisesRegex(ValueError, "missing"):
            self.module.verify_shared_dictionary_source(self.root)

    def test_bundle_wrong_identity_and_reserved_resources_remain_rejected(self) -> None:
        app = self.root / "Lingxi.app"
        extension = app / "PlugIns/LingxiKeyboard.appex"
        extension.mkdir(parents=True)
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.lingxi"}))
        info = {"CFBundleIdentifier": "foreign.keyboard", "NSExtension": {
            "NSExtensionPointIdentifier": "com.apple.keyboard-service"}}
        (extension / "Info.plist").write_bytes(plistlib.dumps(info))
        with self.assertRaisesRegex(ValueError, "identifiers"):
            self.module.bundle(app)
        info["CFBundleIdentifier"] = "com.lingxi.keyboard"
        (extension / "Info.plist").write_bytes(plistlib.dumps(info))
        (extension / "Resources").mkdir()
        with self.assertRaisesRegex(ValueError, "reserved"):
            self.module.bundle(app)

    def test_prerequisites_still_reject_stale_source_provenance(self) -> None:
        evidence = self.root / "evidence"
        evidence.mkdir()
        (evidence / "inputs.json").write_text(json.dumps({
            "files": {}, "rustInputsSHA256": "historical", "rustInputsFileCount": 1}))
        with patch.object(self.module, "EVIDENCE", evidence), \
             patch.object(self.module, "verify_shared_dictionary_source"), \
             patch.object(self.module, "source_digest", return_value=("current", 1)):
            with self.assertRaisesRegex(ValueError, "provenance"):
                self.module.prerequisites()


if __name__ == '__main__':
    unittest.main(verbosity=2)
