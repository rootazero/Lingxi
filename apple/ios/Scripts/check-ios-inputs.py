#!/usr/bin/env python3
"""Read-only selected-gate prerequisites and built-bundle audit. Never invokes Cargo."""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
IOS = ROOT / "apple/ios"
EVIDENCE = ROOT / "docs/eval/assets/2026-11-07-ios27-production-canvas"
FORBIDDEN = r"SecItem|Keychain|Security\.framework|NSURLSession|NSURLConnection|CFNetwork|AVAudioRecorder|AVAudioEngine|SFSpeech|UIPasteboard|CloudProvider|LanguageModelProvider"


def output(*args: str) -> str:
    return subprocess.check_output(args, text=True, cwd=ROOT, stderr=subprocess.STDOUT)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify_files(root: Path, files: dict[str, str]) -> None:
    for relative, expected in files.items():
        path = root / relative
        if not path.is_file():
            raise ValueError(f"missing prerequisite {relative}; see run-ios-gates.sh --help")
        if sha256(path) != expected:
            raise ValueError(f"SHA256 mismatch: {relative}; do not admit stale/unreviewed artifacts")


def verify_shared_dictionary_source(root: Path) -> None:
    for name in ["base.lx", "domain.lx", "NOTICE-base.txt", "NOTICE-domain.txt"]:
        path = root / name
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"missing complete shared dictionary input: {path}")


def verify_complete_dictionary(root: Path, source: Path | None = None) -> None:
    manifest_path = root / "dictionary-manifest.json"
    if not manifest_path.is_file():
        raise ValueError("complete dictionary manifest is missing")
    manifest = json.loads(manifest_path.read_text())
    if manifest.get("schema") != 1 or manifest.get("complete") is not True:
        raise ValueError("dictionary manifest is not a complete v1 resource")
    files = manifest.get("files", {})
    names = ["base.lx", "domain.lx", "NOTICE-base.txt", "NOTICE-domain.txt"]
    for name in names:
        path = root / name
        entry = files.get(name, {})
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"complete dictionary file is missing: {name}")
        if entry.get("bytes") != path.stat().st_size or entry.get("sha256") != sha256(path):
            raise ValueError(f"complete dictionary manifest mismatch: {name}")
    if source is not None:
        verify_shared_dictionary_source(source)
        for name in names:
            if sha256(root / name) != sha256(source / name):
                raise ValueError(f"embedded dictionary differs from shared source: {name}")


def verify_platform(load_commands: str, *, simulator: bool) -> None:
    if simulator:
        platforms = re.findall(r"^\s*platform (\S+)", load_commands, re.M)
        if not platforms or any(p not in ("7", "IOSSIMULATOR") for p in platforms):
            raise ValueError("archive platform is not exclusively iOS Simulator (7)")
        if "LC_VERSION_MIN_MACOSX" in load_commands or "LC_VERSION_MIN_IPHONEOS" in load_commands:
            raise ValueError("native/device archive platform rejected for simulator")
    elif "LC_VERSION_MIN_IPHONEOS" not in load_commands and not re.search(r"platform (2|IOS)\s", load_commands):
        raise ValueError("archive platform is not iOS device")


def verify_symbols(text: str) -> None:
    match = re.search(FORBIDDEN, text, re.I)
    if match:
        raise ValueError(f"forbidden dependency/API symbol: {match.group()}")


def verify_group(entitlements: dict) -> None:
    if entitlements.get("com.apple.security.application-groups") != ["group.com.lingxi.shared"]:
        raise ValueError("App Group must be exactly group.com.lingxi.shared")


def verify_launch_chain(project: str, package: str) -> None:
    if any(t in project for t in ["PBXShellScriptBuildPhase", "PBXBuildRule", "shellScript"]):
        raise ValueError("uninspected Xcode launch chain: new build script/rule")
    if re.search(r"\.(plugin|package)\s*\(", package):
        raise ValueError("uninspected SwiftPM launch chain: external package or plugin")


def source_digest() -> tuple[str, int]:
    paths = sorted(p for p in output("git", "ls-files", "-z", "--", "core", "Cargo.toml", "Cargo.lock", ".cargo").split("\0") if p)
    digest = hashlib.sha256()
    for path in paths:
        digest.update(path.encode() + b"\0" + (ROOT / path).read_bytes() + b"\0")
    return digest.hexdigest(), len(paths)


def plist(path: Path) -> dict:
    with path.open("rb") as file:
        return plistlib.load(file)


def source_audit() -> None:
    verify_launch_chain((IOS / "LingxiIOS.xcodeproj/project.pbxproj").read_text(),
                        (IOS / "Package.swift").read_text())
    for relative in ["LingxiIOS.entitlements", "LingxiKeyboard/LingxiKeyboard.entitlements"]:
        verify_group(plist(IOS / relative))
    info = plist(IOS / "LingxiKeyboard/Info.plist")["NSExtension"]
    if info["NSExtensionPointIdentifier"] != "com.apple.keyboard-service":
        raise ValueError("missing keyboard extension point")
    if info["NSExtensionAttributes"].get("RequestsOpenAccess") is not True:
        raise ValueError("unexpected Full Access declaration")
    for directory in ["Sources", "LingxiKeyboard", "LingxiApp"]:
        for path in (IOS / directory).rglob("*"):
            if path.suffix in [".swift", ".h", ".c"]:
                verify_symbols(path.read_text())
    print("source declarations/dependency audit PASS (not runtime network interception)")


def prerequisites() -> None:
    manifest = json.loads((EVIDENCE / "inputs.json").read_text())
    verify_files(ROOT, manifest["files"])
    verify_shared_dictionary_source(ROOT / "core/data/out")
    if source_digest() != (manifest["rustInputsSHA256"], manifest["rustInputsFileCount"]):
        raise ValueError("Rust inputs changed: existing archive provenance no longer admitted")
    installed = output("rustup", "target", "list", "--installed").splitlines()
    for target in ["aarch64-apple-ios", "aarch64-apple-ios-sim"]:
        if target not in installed:
            raise ValueError(f"missing installed Rust target {target}; no automatic installation")
        archive = str(ROOT / "core/target" / target / "release/libffi.a")
        if output("xcrun", "lipo", "-archs", archive).strip() != "arm64":
            raise ValueError(f"wrong archive architecture: {target}")
        verify_platform(output("xcrun", "otool", "-l", archive), simulator=target.endswith("-sim"))
    source_audit()
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    matches = [(runtime, d) for runtime, ds in devices.items() for d in ds
               if d["udid"] == "C43F405F-6C9F-4CFA-BEC9-5E479DC987CD"]
    if len(matches) != 1 or "iOS-27-2" not in matches[0][0]:
        raise ValueError("required existing iOS27.2 simulator unavailable; do not download a runtime")
    print(f"reused archive/resource provenance PASS; Rust inputs {manifest['rustInputsSHA256']}")
    print("Rust target/platform/architecture checks PASS; no Cargo executed")
    print(output("xcodebuild", "-version").strip())


def verify_results(summary: dict, tests: dict) -> None:
    if summary.get("result") != "Passed" or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0:
        raise ValueError("selected results failed/skipped; not an automated pass")
    def nodes(value: object) -> list[dict]:
        if isinstance(value, dict):
            return [value] + [n for v in value.values() for n in nodes(v)]
        if isinstance(value, list):
            return [n for v in value for n in nodes(v)]
        return []
    all_nodes = nodes(tests)
    for name, minimum in {"KeyboardFlowIntegrationTests": 9, "KeyboardVisualEvidenceTests": 1,
                          "RustFFISmokeTests": 2, "BuildConfigurationTests": 9}.items():
        suite = next((n for n in all_nodes if n.get("nodeType") == "Test Suite" and n.get("name") == name), {})
        cases = [n for n in nodes(suite) if n.get("nodeType") == "Test Case"]
        if len(cases) < minimum or any(n.get("result") != "Passed" for n in cases):
            raise ValueError(f"selected suite missing/incomplete: {name}; expected >={minimum} passing declarations")


def results(path: Path) -> None:
    summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(path)))
    tests = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(path)))
    verify_results(summary, tests)
    print(f"selected suite inventory PASS; {summary['passedTests']} declarations, 0 failed/skipped")
    print(f"runtime warnings: {len(summary.get('runtimeWarnings', []))}")


def signed_bundle(app: Path) -> None:
    if not app.is_dir():
        raise ValueError(f"archive application bundle is missing: {app}")
    output("codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app))
    print(f"signed device/archive bundle verification PASS: {app}")


def bundle(app: Path) -> None:
    extension = app / "PlugIns/LingxiKeyboard.appex"
    info = plist(extension / "Info.plist")
    if info["CFBundleIdentifier"] != plist(app / "Info.plist")["CFBundleIdentifier"] + ".keyboard":
        raise ValueError("built app/extension identifiers do not match containment")
    if info["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.keyboard-service":
        raise ValueError("built keyboard extension metadata missing")
    if (extension / "Resources").exists() or (extension / "Contents").exists():
        raise ValueError("reserved flat bundle resource directory")
    verify_complete_dictionary(extension / "Dictionaries", ROOT / "core/data/out")
    for directory in [app, extension]:
        executable = directory / plist(directory / "Info.plist")["CFBundleExecutable"]
        verify_symbols(output("xcrun", "nm", "-u", str(executable)))
        verify_symbols(output("xcrun", "otool", "-L", str(executable)))
    print("built resource/embed/metadata/imported-symbol audit PASS; simulator bundle")
    print("Source entitlements checked; device signing/provisioning and runtime interception NOT RUN")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["prerequisites"]:
            prerequisites()
        elif len(sys.argv) == 3 and sys.argv[1] == "bundle":
            bundle(Path(sys.argv[2]))
        elif len(sys.argv) == 3 and sys.argv[1] == "signed":
            signed_bundle(Path(sys.argv[2]))
        elif len(sys.argv) == 3 and sys.argv[1] == "results":
            results(Path(sys.argv[2]))
        else:
            raise ValueError("usage: check-ios-inputs.py prerequisites | bundle APP_PATH | signed APP_PATH | results XCRESULT")
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"iOS gate prerequisite/audit FAILED: {error}")
