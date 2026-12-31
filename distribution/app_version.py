#!/usr/bin/env python3
"""Shows or sets the App version on every platform.

Usage: app_version.py [YY.M.D]

The version is the release date without leading zeros. A second release on one day
uses the next day's date.
Cargo package versions are internal and never shown, so they are not touched.
"""
import argparse
import re
from pathlib import Path

try:
    from . import release
except ImportError:
    import release

REPO = Path(__file__).resolve().parents[1]


def plist(key: str, kind: str) -> str:
    return rf"(<key>{key}</key>\s*<{kind}>)([^<]*)(</{kind}>)"


SHORT, BUILD = plist("CFBundleShortVersionString", "string"), plist("CFBundleVersion", "string")
JSON_SHORT, JSON_BUILD = r'(\n  "version": ")([^"]*)(")', r'(\n  "build": )(\d+)(,)'
# File, version pattern and build pattern.
PLACES = [
    ("apple/macos/Sources/MacInputMethodApp/Info.plist", SHORT, BUILD),
    ("apple/ios/LingxiApp/Info.plist", SHORT, BUILD),
    ("apple/ios/LingxiKeyboard/Info.plist", SHORT, BUILD),
    ("platform-only/android/app/build.gradle.kts", r'(versionName = ")([^"]*)(")', r"(versionCode = )(\d+)(\n)"),
    ("nsh/desktop/nsh.json", JSON_SHORT, JSON_BUILD),
    ("nsh/mobile/nsh.json", JSON_SHORT, JSON_BUILD),
    ("platform-only/linux/fcitx5/CMakeLists.txt", r"(project\(lingxi-fcitx5 VERSION )([\d.]+)( )", None),
]


def build_number(version: str) -> str:
    """Grows with every release, as the stores require."""
    return "".join(f"{part:02}" for part in release.parse_version(version))


def found(text: str, pattern: str, path: str) -> re.Match:
    matches = list(re.finditer(pattern, text))
    if len(matches) != 1:
        raise ValueError(f"{path}: expected one version field, found {len(matches)}")
    return matches[0]


def current(repo: Path = REPO) -> str:
    """The version every platform agrees on."""
    path, pattern, *_ = PLACES[0]
    version = found((repo / path).read_text(encoding="utf-8"), pattern, path)[2]
    number = build_number(version)
    for path, short, build in PLACES:
        text = (repo / path).read_text(encoding="utf-8")
        for pattern, value in ((short, version), (build, number)):
            if pattern and (actual := found(text, pattern, path)[2]) != value:
                raise ValueError(f"{path}: found {actual}, expected {value}; run app_version.py {version}")
    return version


def write(version: str, repo: Path = REPO) -> None:
    number, changed = build_number(version), {}
    for path, short, build in PLACES:
        text = (repo / path).read_bytes().decode("utf-8")
        for pattern, value in ((short, version), (build, number)):
            if pattern:
                match = found(text, pattern, path)
                text = text[:match.start(2)] + value + text[match.end(2):]
        changed[repo / path] = text
    for path, text in changed.items():
        path.write_bytes(text.encode("utf-8"))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("version", nargs="?")
    if version := parser.parse_args().version:
        write(version)
    print(current())


if __name__ == "__main__":
    main()
