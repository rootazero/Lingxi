"""Build-owned current FFI receipt. Historical inputs.json remains a separate gate."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

RESOURCE_SPEC = importlib.util.spec_from_file_location(
    "ios_dictionary_resources", Path(__file__).resolve().with_name("ios_dictionary_resources.py"))
RESOURCES = importlib.util.module_from_spec(RESOURCE_SPEC)
RESOURCE_SPEC.loader.exec_module(RESOURCES)
INPUT_ROOTS = ("Cargo.toml", "Cargo.lock", ".cargo", "core", "rust-toolchain",
               "rust-toolchain.toml", "apple/ios/Scripts")
BUILD_ENV = ("RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "RUSTC", "RUSTC_WRAPPER",
             "RUSTC_WORKSPACE_WRAPPER", "RUSTUP_TOOLCHAIN", "CARGO_HOME", "DEVELOPER_DIR",
             "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "IPHONEOS_DEPLOYMENT_TARGET", "CC", "AR", "CFLAGS")


def output(root: Path, *args: str) -> str:
    return subprocess.check_output(args, cwd=root, text=True, stderr=subprocess.STDOUT)


def equal(actual: object, expected: object, label: str) -> None:
    if json.dumps(actual, sort_keys=True) != json.dumps(expected, sort_keys=True):
        raise ValueError(f"current receipt {label} mismatch")


def path_in(root: Path, relative: str) -> Path:
    path = root / relative
    if (not isinstance(relative, str) or Path(relative).is_absolute()
            or Path(relative).as_posix() != relative or ".." in Path(relative).parts
            or path.resolve() != path.absolute() or not path.is_relative_to(root)):
        raise ValueError(f"foreign or symlinked current receipt path: {relative}")
    return path


def record(root: Path, relative: str) -> dict:
    path = path_in(root, relative)
    if not path.is_file() or not path.stat().st_size:
        raise ValueError(f"missing or non-regular current input/artifact: {relative}")
    return metadata(path)


def metadata(path: Path) -> dict:
    with path.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    return {"bytes": path.stat().st_size, "sha256": digest}


def snapshot(root: Path) -> dict:
    tracked = set(output(root, "git", "ls-files", "-z", "--", *INPUT_ROOTS).split("\0")) - {""}
    untracked = set(output(root, "git", "ls-files", "--others", "--exclude-standard", "-z", "--", *INPUT_ROOTS).split("\0")) - {""}
    paths = sorted(p for p in tracked | untracked if not p.startswith(("core/target/", "core/data/out/")))
    inputs = {}
    for relative in paths:
        path = path_in(root, relative)
        # Empty source/config files are legal; archives/resources must be nonempty.
        if not path.is_file():
            raise ValueError(f"missing or non-regular current input: {relative}")
        inputs[relative] = {**metadata(path), "mode": path.stat().st_mode & 0o777,
                            "tracked": relative in tracked}
    resources = {}  # Dictionaries are released independently, outside App builds.
    tools = {"rustc": output(root, "rustc", "-vV"),
             "installedTargets": output(root, "rustup", "target", "list", "--installed").splitlines(),
             "xcode": output(root, "xcodebuild", "-version"),
             "clang": output(root, "xcrun", "clang", "--version")}
    for sdk in ("macosx", "iphoneos", "iphonesimulator"):
        tools[sdk] = {key: output(root, "xcrun", "--sdk", sdk, flag).strip()
                      for key, flag in (("path", "--show-sdk-path"), ("version", "--show-sdk-version"))}
    return {"repository": str(root), "head": output(root, "git", "rev-parse", "HEAD").strip(),
            "inputs": inputs, "resources": resources, "tools": tools,
            "buildEnvironment": {key: os.environ[key] for key in BUILD_ENV if key in os.environ}}


def targets(state: dict) -> dict[str, str]:
    match = re.search(r"^host: (\S+)$", state["tools"]["rustc"], re.M)
    host = match[1] if match else ""
    if host not in {"aarch64-apple-darwin", "x86_64-apple-darwin"}:
        raise ValueError(f"unsupported native host target: {host}")
    result = {"native": host, "device": "aarch64-apple-ios", "simulator": "aarch64-apple-ios-sim"}
    if not set(result.values()) <= set(state["tools"]["installedTargets"]):
        raise ValueError("required Rust targets are not installed; no automatic installation")
    return result


def commands(root: Path, run: Path, selected: dict) -> list[dict]:
    return [{"argv": [str(root / "apple/ios/Scripts/cargo-guarded.sh"), "cargo", "build",
                      "--manifest-path", str(root / "Cargo.toml"), "--package", "ffi", "--release",
                      "--locked", "--offline", "--target-dir", str(run / "target"), "--target", target],
             "exit": 0} for target in selected.values()]


def archive(root: Path, relative: str, target: str) -> dict:
    metadata = record(root, relative)
    path = str(root / relative)
    architecture = "x86_64" if target == "x86_64-apple-darwin" else "arm64"
    if output(root, "xcrun", "lipo", "-archs", path).strip() != architecture:
        raise ValueError(f"wrong archive architecture: {relative}")
    platform = 7 if target.endswith("-sim") else 2 if target.endswith("-ios") else 1
    load = output(root, "xcrun", "otool", "-l", path)
    actual = re.findall(r"^\s*platform (\S+)", load, re.M)
    names = {1: "MACOS", 2: "IOS", 7: "IOSSIMULATOR"}
    legacy = re.findall(r"^\s*cmd (LC_VERSION_MIN_\S+)", load, re.M)
    legacy_expected = {1: "LC_VERSION_MIN_MACOSX", 2: "LC_VERSION_MIN_IPHONEOS"}.get(platform)
    if (not (actual or legacy) or any(value not in {str(platform), names[platform]} for value in actual)
            or any(command != legacy_expected for command in legacy)):
        raise ValueError(f"wrong archive platform (expected exclusively {platform}): {relative}")
    return {**metadata, "architecture": architecture, "platform": platform}


def artifact_paths(run_relative: str, selected: dict) -> dict:
    return {role: {"target": target,
                   "path": "core/target/release/libffi.a" if role == "native" else f"core/target/{target}/release/libffi.a",
                   "freshPath": f"{run_relative}/target/{target}/release/libffi.a"}
            for role, target in selected.items()}


def artifacts(root: Path, run_relative: str, selected: dict) -> dict:
    result = {}
    for role, paths in artifact_paths(run_relative, selected).items():
        fresh = archive(root, paths["freshPath"], paths["target"])
        fixed = archive(root, paths["path"], paths["target"])
        equal(fixed, fresh, f"{role} fixed/fresh archive")
        result[role] = {**paths, **fixed}
    return result


def no_duplicates(pairs: list) -> dict:
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate current receipt field: {key}")
        result[key] = value
    return result


def verify(root: Path, receipt: Path) -> dict:
    root = root.resolve()
    value = json.loads(receipt.read_text(), object_pairs_hook=no_duplicates)
    keys = {"schema", "runDirectory", "before", "after", "commands", "artifacts", "previousArtifacts"}
    if not isinstance(value, dict) or set(value) != keys or type(value["schema"]) is not int or value["schema"] != 1:
        raise ValueError("wrong current receipt schema/fields")
    relative = value["runDirectory"]
    if not isinstance(relative, str) or not re.fullmatch(r"apple/ios/\.build/current-rust-[a-z0-9_]+", relative):
        raise ValueError("foreign current build runDirectory")
    run = path_in(root, relative)
    state = snapshot(root)
    equal(value["before"], state, "input snapshot before")
    equal(value["after"], state, "input snapshot after")
    selected = targets(state)
    equal(value["commands"], commands(root, run, selected), "successful guarded commands")
    equal(value["artifacts"], artifacts(root, relative, selected), "exact artifacts")
    previous = value["previousArtifacts"]
    if not isinstance(previous, dict) or set(previous) != set(selected):
        raise ValueError("wrong previous artifact file set")
    for role, entry in previous.items():
        backup = f"{relative}/previous/{role}.a"
        if entry is not None:
            equal(entry, {"path": backup, **record(root, backup)}, "previous archive backup")
        elif (root / backup).exists():
            raise ValueError("unrecorded previous archive backup")
    RESOURCES.verify_no_bundled_dictionaries(root / "apple/ios/LingxiKeyboard/Dictionaries")
    return value


def write_json(path: Path, value: dict) -> None:
    path.write_text(json.dumps(value, sort_keys=True, indent=2) + "\n")


def build(root: Path, receipt: Path) -> None:
    root = root.resolve()
    receipt = receipt.absolute()
    if receipt.exists() or receipt.is_symlink():
        raise ValueError("current receipt already exists; choose a new receipt path")
    relative_receipt = receipt.relative_to(root)
    path_in(root, relative_receipt.as_posix())
    # Publication must not add captured source inputs or replace build artifacts.
    if (receipt.suffix != ".json" or not (
            relative_receipt.parent == Path("apple/ios/.build")
            or relative_receipt.parts[:2] == (".superpowers", "sdd"))):
        raise ValueError("current receipt must be in an ignored evidence location")
    try:
        output(root, "git", "check-ignore", "--", relative_receipt.as_posix())
    except subprocess.CalledProcessError as error:
        raise ValueError("current receipt evidence location must be Git-ignored") from error
    build_root = path_in(root, "apple/ios/.build")
    build_root.mkdir(parents=True, exist_ok=True)
    if not output(root, "git", "check-ignore", "apple/ios/.build/current-rust-probe").strip():
        raise ValueError("current build directory must be Git-ignored")
    run = Path(tempfile.mkdtemp(prefix="current-rust-", dir=build_root))
    relative = str(run.relative_to(root))
    attempt = {"schema": 1, "runDirectory": relative, "commands": []}
    try:
        before = snapshot(root)
        attempt["before"] = before
        selected = targets(before)
        RESOURCES.verify_no_bundled_dictionaries(root / "apple/ios/LingxiKeyboard/Dictionaries")
        for index, command in enumerate(commands(root, run, selected)):
            with (run / f"cargo-{index}.log").open("w") as log:
                status = subprocess.run(command["argv"], cwd=root, stdout=log, stderr=subprocess.STDOUT).returncode
            attempt["commands"].append({**command, "exit": status})
            write_json(run / "attempt.json", attempt)
            if status:
                raise ValueError(f"guarded offline build failed ({status}); see {run / f'cargo-{index}.log'}")
        paths = artifact_paths(relative, selected)
        for entry in paths.values():
            archive(root, entry["freshPath"], entry["target"])
        after = snapshot(root)
        attempt["after"] = after
        equal(after, before, "build input snapshot drift")
        previous = {}
        for role, entry in paths.items():
            fixed = path_in(root, entry["path"])
            backup = f"{relative}/previous/{role}.a"
            previous[role] = None
            if fixed.exists():
                previous[role] = {"path": backup, **record(root, entry["path"])}
                (root / backup).parent.mkdir(exist_ok=True)
                shutil.copy2(fixed, root / backup)
            fixed.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=fixed.parent, delete=False) as pending:
                pending_path = Path(pending.name)
            try:
                shutil.copyfile(root / entry["freshPath"], pending_path)
                pending_path.replace(fixed)
            finally:
                pending_path.unlink(missing_ok=True)
        value = {"schema": 1, "runDirectory": relative, "before": before, "after": after,
                 "commands": attempt["commands"], "previousArtifacts": previous,
                 "artifacts": artifacts(root, relative, selected)}
        # Validate the whole receipt before publishing success; no register-only entry point.
        pending_receipt = run / "receipt.pending.json"
        write_json(pending_receipt, value)
        verify(root, pending_receipt)
        receipt.parent.mkdir(parents=True, exist_ok=True)
        pending_receipt.replace(receipt)
        print(f"current guarded offline FFI build/receipt PASS: {receipt}")
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        attempt["error"] = str(error)
        raise
    finally:
        write_json(run / "attempt.json", attempt)


if __name__ == "__main__":
    try:
        if len(sys.argv) != 3 or sys.argv[1] != "build":
            raise ValueError("usage: ios_current_provenance.py build NEW_WORKTREE_RECEIPT")
        build(Path(__file__).resolve().parents[3], Path(sys.argv[2]))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"current FFI provenance FAILED: {error}")
