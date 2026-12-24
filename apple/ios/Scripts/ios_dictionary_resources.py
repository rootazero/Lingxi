"""Remove obsolete generated iOS dictionary assets; installed data belongs in App Group/dict."""
from pathlib import Path
import sys

LEGACY_NAMES = {
    "base.lx", "domain.lx", "seed.lx", "lingxi_dictionary.lx",
    "english-words.tsv", "emoji-annotations.tsv", "emoji-search.tsv", "levels-en.tsv",
    "aux-strokes.tsv", "aux-strokes-metadata.json", "aux-strokes-manifest.json",
    "wanxiang.tsv", "wanxiang-metadata.json", "moqi.tsv", "moqi-metadata.json", "table.tsv", "dictionary-manifest.json",
    "NOTICE-base.txt", "NOTICE-domain.txt", "NOTICE-seed.txt", "NOTICE-emoji.txt",
    "NOTICE-wanxiang.txt", "NOTICE-moqi.txt",
    "NOTICE-levels-en.txt", "NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt",
    "LICENSE-esdb.txt", "LICENSE-cspell-software-terms.txt", "LICENSE-typos.txt",
}


def verify_no_bundled_dictionaries(root: Path) -> None:
    if not root.exists():
        return
    unexpected = [path.relative_to(root).as_posix() for path in root.rglob("*")
                  if path.name in LEGACY_NAMES or path.suffix.lower() in {".lx", ".tsv"}]
    if unexpected:
        raise ValueError(f"bundled dictionaries are forbidden; use independent distribution: {', '.join(sorted(unexpected))}")


def prepare(repo: Path) -> Path:
    destination = repo / "apple/ios/LingxiKeyboard/Dictionaries"
    # Only delete artifacts owned by the former build stage. Never inspect the user's App Group.
    for name in LEGACY_NAMES:
        (destination / name).unlink(missing_ok=True)
    verify_no_bundled_dictionaries(destination)
    return destination


if __name__ == "__main__":
    if len(sys.argv) != 1:
        sys.exit("Dictionary bundling flags are obsolete; use independent dictionary distribution.")
    try:
        destination = prepare(Path(__file__).resolve().parents[3])
    except (OSError, ValueError) as error:
        sys.exit(f"prepare-ios-resources.sh: error: {error}")
    print(f"iOS dictionary bundling disabled: {destination}")
