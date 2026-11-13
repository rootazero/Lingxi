"""Shared staging and live bundle contract; historical receipts are not inputs."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

OUT_NAMES = (
    "base.lx", "domain.lx", "NOTICE-base.txt", "NOTICE-domain.txt",
    "english-words.tsv", "emoji-annotations.tsv", "NOTICE-emoji.txt",
    "aux-strokes.tsv", "aux-strokes-manifest.json", "NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt",
)
LICENSE_SOURCES = ("esdb", "cspell-software-terms", "typos")
NATIVE_NAMES = ("base.lx", "domain.lx", "english-words.tsv", "emoji-annotations.tsv")
MANIFEST = "dictionary-manifest.json"
LIGHT = "lingxi_dictionary.lx"


def complete_sources(repo: Path, source: Path) -> dict[str, Path]:
    return {
        **{name: source / name for name in OUT_NAMES},
        **{name: repo / "core/data/levels" / name for name in ("levels-en.tsv", "NOTICE-levels-en.txt")},
        **{f"LICENSE-{name}.txt": repo / "core/assets/licenses" / name / "LICENSE" for name in LICENSE_SOURCES},
    }


def validate_native(repo: Path, sources: dict[str, Path]) -> None:
    auxiliary = subprocess.run(
        [sys.executable, str(repo / "core/tools/auxiliary/verify_strokes.py"),
         "--directory", str(sources["aux-strokes.tsv"].parent)],
        capture_output=True, text=True,
    )
    if auxiliary.returncode:
        raise ValueError(f"auxiliary resource validation failed: {auxiliary.stderr.strip()}")
    validator = repo / "core/target/release/lingxi"
    if not validator.is_file() or not os.access(validator, os.X_OK):
        raise ValueError(
            f"native resource validator is unavailable: {validator}; build it with "
            f"{repo / 'apple/ios/Scripts/cargo-guarded.sh'} cargo build --release --locked --offline "
            f"--manifest-path {repo / 'Cargo.toml'} --target-dir {repo / 'core/target'} -p cli")
    arguments = [str(validator), "validate-resources"]
    for flag, name in zip(("--base", "--domain", "--english", "--emoji"), NATIVE_NAMES):
        arguments.extend((flag, str(sources[name])))
    result = subprocess.run(arguments, capture_output=True, text=True)
    if result.returncode:
        raise ValueError(f"native resource validation failed ({result.returncode}): {result.stderr.strip()}")


def valid_levels(path: Path) -> bool:
    with path.open(encoding="utf-8") as file:
        has_rows = False
        for line in file:
            row = line.rstrip("\r\n")
            if not row.strip() or row.startswith("#"):
                continue
            columns = row.split("\t")
            if (len(columns) != 2 or not columns[1].strip()
                    or columns[0] not in {"A1", "A2", "B1", "B2", "C1", "C2"}):
                return False
            has_rows = True
        return has_rows

def require_file(path: Path) -> None:
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ValueError(f"missing, empty, or non-regular dictionary resource: {path}")


def validate_format(path: Path, name: str) -> None:
    require_file(path)
    try:
        if name in NATIVE_NAMES:
            return  # The CLI uses the real Rust loaders, not a second Python parser.
        if name == "levels-en.tsv":
            valid = valid_levels(path)
        else:
            valid = bool(path.read_text(encoding="utf-8").strip())
    except UnicodeError as error:
        raise ValueError(f"invalid UTF-8 dictionary resource: {path}") from error
    if not valid:
        raise ValueError(f"invalid dictionary resource format: {path}")


def metadata(path: Path) -> dict[str, int | str]:
    with path.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    return {"bytes": path.stat().st_size, "sha256": digest}


def verify_complete_dictionary(root: Path, source: Path, repo: Path) -> None:
    manifest_path = root / MANIFEST
    require_file(manifest_path)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if (not isinstance(manifest, dict) or manifest.get("schema") != 1
            or manifest.get("complete") is not True or manifest.get("source") != "core/data/out"):
        raise ValueError("dictionary manifest is not a complete canonical v1 resource")
    sources = complete_sources(repo, source)
    files = manifest.get("files")
    if not isinstance(files, dict) or set(files) != set(sources):
        raise ValueError("complete dictionary manifest has the wrong file set")
    if {path.name for path in root.iterdir()} - {".gitkeep"} != set(sources) | {MANIFEST}:
        raise ValueError("embedded dictionary directory has the wrong file set")
    for name, authoritative in sources.items():
        path = root / name
        require_file(path)
        actual = metadata(path)
        if files[name] != actual:
            raise ValueError(f"complete dictionary manifest mismatch: {name}")
        validate_format(authoritative, name)
        if actual != metadata(authoritative):
            raise ValueError(f"embedded dictionary differs from shared source: {name}")
    validate_native(repo, sources)


def stage(repo: Path, mode: str, source: Path, destination: Path) -> None:
    complete = mode == "full"
    if not source.is_absolute() or (not complete and source.suffix != ".lx"):
        raise ValueError(f"expected an absolute dictionary {'directory' if complete else '.lx path'}: {source}")
    canonical = repo / "core/data/out"
    complete_inputs = complete_sources(repo, source)
    inputs = complete_inputs if complete else {LIGHT: source}
    known = set(complete_inputs) | {LIGHT, MANIFEST}
    if destination.exists() and (set(path.name for path in destination.iterdir()) - known - {".gitkeep"}):
        raise ValueError(f"unexpected assets in staged dictionary directory: {destination}")
    for name, path in inputs.items():
        if complete:
            validate_format(path, name)
        else:
            require_file(path)
    if complete:
        validate_native(repo, inputs)

    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        pending = Path(temp)
        for name, path in inputs.items():
            shutil.copyfile(path, pending / name)
        manifest = {
            "schema": 1, "complete": complete,
            "source": ("core/data/out" if source.resolve() == canonical.resolve() else "provided-full-dictionaries")
            if complete else source.name,
            "files": {name: metadata(pending / name) for name in inputs},
        }
        (pending / MANIFEST).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        destination.mkdir(exist_ok=True)
        for name in known - set(inputs) - {MANIFEST}:
            (destination / name).unlink(missing_ok=True)
        for name in (*inputs, MANIFEST):
            (pending / name).replace(destination / name)


if __name__ == "__main__":
    repo = Path(__file__).resolve().parents[3]
    mode, raw_source = sys.argv[1:]
    destination = repo / "apple/ios/LingxiKeyboard/Dictionaries"
    try:
        stage(repo, mode, Path(raw_source), destination)
    except (OSError, ValueError) as error:
        sys.exit(f"prepare-ios-resources.sh: error: {error}")
    print(f"staged {'complete' if mode == 'full' else 'lightweight/test'} iOS resources: {destination}")
