"""Build a deterministic emoji-to-source-word annotation resource."""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from collections import defaultdict
from collections.abc import Iterable
from pathlib import Path

RESOURCE_HEADER = "# lingxi-emoji-resource-v1 word emoji"
SEARCH_RESOURCE_HEADER = "# lingxi-emoji-search-resource-v1 id category zh en aliases text"
MAX_SEARCH_FIELD_BYTES = 512
MAX_SEARCH_FILE_BYTES = 8 * 1024 * 1024


def _search_id(text: str) -> str:
    return "".join(f"{ord(character):04x}" for character in text)


def _read_search_aliases(path: Path) -> dict[str, str]:
    result: dict[str, str] = {}
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 2 or not all(fields):
            raise EmojiResourceError(f"invalid search alias row at line {number}")
        alias, text = (field.strip() for field in fields)
        if alias in result and result[alias] != text:
            raise EmojiResourceError(f"duplicate search alias at line {number}: {alias}")
        result[alias] = text
    return result


def _read_symbols(path: Path) -> list[tuple[str, str, str, str, str, str]]:
    rows = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = line.split("\t")
        if fields[:1] == ["id"]:
            continue
        if len(fields) != 6:
            raise EmojiResourceError(f"invalid symbol row at line {number}")
        rows.append(tuple(field.strip() for field in fields))
    return rows


def build_search_rows(unicode_dir: Path, aliases_path: Path, symbols_path: Path) -> list[str]:
    """Build the six-column searchable resource from CLDR and local curated inputs."""
    paths = {name: unicode_dir / name for name in SOURCE_FILES}
    missing = [str(path) for path in paths.values() if not path.exists()]
    if missing:
        raise FileNotFoundError(", ".join(missing))
    official = parse_emoji_test(paths["emoji-test.txt"].read_text(encoding="utf-8"))
    records: dict[str, dict[str, object]] = {}
    for language, name in (("zh", "cldr-zh.xml"), ("en", "cldr-en.xml")):
        for text, _short, word in parse_cldr_annotations(paths[name].read_text(encoding="utf-8")):
            if text not in official:
                continue
            item = records.setdefault(text, {"zh": [], "en": [], "aliases": []})
            item[language].append(word.casefold() if language == "en" else word)
    for item_id, category, zh, en, aliases, text in _read_symbols(symbols_path):
        item = records.setdefault(text, {"zh": [], "en": [], "aliases": []})
        item["category"] = category
        item["zh"].extend(filter(None, [zh]))
        item["en"].extend(filter(None, [en]))
        item["aliases"].extend(filter(None, aliases.split("|")))
    for alias, text in _read_search_aliases(aliases_path).items():
        item = records.setdefault(text, {"zh": [], "en": [], "aliases": []})
        item["aliases"].append(alias)
    rows = []
    for text, item in records.items():
        zh = "|".join(dict.fromkeys(item.get("zh", [])))
        en = "|".join(dict.fromkeys(item.get("en", [])))
        aliases = "|".join(dict.fromkeys(item.get("aliases", [])))
        category = item.get("category", "emoji")
        row = "\t".join((_search_id(text), str(category), zh, en, aliases, text))
        if any(len(field.encode("utf-8")) > MAX_SEARCH_FIELD_BYTES for field in row.split("\t")):
            raise EmojiResourceError(f"search field exceeds {MAX_SEARCH_FIELD_BYTES} bytes")
        rows.append(row)
    rows.sort(key=lambda row: row.split("\t", 1)[0])
    if len(set(row.split("\t", 1)[0] for row in rows)) != len(rows):
        raise EmojiResourceError("search resource contains duplicate IDs")
    resource = SEARCH_RESOURCE_HEADER + "\n" + "\n".join(rows) + "\n"
    if len(resource.encode("utf-8")) > MAX_SEARCH_FILE_BYTES:
        raise EmojiResourceError("search resource exceeds 8 MiB")
    return rows


def render_search_resource(rows: Iterable[str]) -> str:
    return SEARCH_RESOURCE_HEADER + "\n" + "\n".join(rows) + "\n"
UNICODE_DIR = "unicode"
DOWNLOAD_TIMEOUT_SECONDS = 30
DOWNLOAD_CHUNK_BYTES = 64 * 1024
MAX_DOWNLOAD_BYTES = 8 * 1024 * 1024
MAX_EMOJI_FILE_BYTES = 8 * 1024 * 1024
MAX_EMOJI_ENTRIES = 200_000
MAX_EMOJI_WORD_BYTES = 256
MAX_EMOJI_BYTES = 64
SOURCE_FILES = {
    "cldr-zh.xml": (
        "https://raw.githubusercontent.com/unicode-org/cldr/release-47/common/annotations/zh.xml",
        "06b289e1b563199df2e2c51ab93ca8a3780a57a7ee82f4600828936c8323af0d",
    ),
    "cldr-en.xml": (
        "https://raw.githubusercontent.com/unicode-org/cldr/release-47/common/annotations/en.xml",
        "b33e2e88ed2fb8c438c1efa9747b9d845e8d7d74ef0c32342a805c0f46fdd7ec",
    ),
    "emoji-test.txt": (
        "https://www.unicode.org/Public/emoji/15.1/emoji-test.txt",
        "d876ee249aa28eaa76cfa6dfaa702847a8d13b062aa488d465d0395ee8137ed9",
    ),
}

_EMOJI_TEST_LINE = re.compile(r"^([0-9A-F ]+)\s*;\s*([^#]+?)\s+#\s+(.+)$")


class EmojiResourceError(ValueError):
    """The emoji source or generated resource violates its loading contract."""


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_emoji_test(text: str) -> set[str]:
    """Return only fully-qualified emoji sequences from emoji-test.txt."""
    result: set[str] = set()
    for line in text.splitlines():
        match = _EMOJI_TEST_LINE.match(line.strip())
        if match is None or match.group(2).strip() != "fully-qualified":
            continue
        try:
            result.add("".join(chr(int(codepoint, 16)) for codepoint in match.group(1).split()))
        except ValueError as error:
            raise EmojiResourceError(f"invalid emoji-test codepoint: {line}") from error
    if not result:
        raise EmojiResourceError("emoji-test.txt has no fully-qualified emoji")
    return result


def render_runtime_sequence_table(sequences: Iterable[str]) -> str:
    """Render the sorted exact sequence table embedded in the Rust runtime."""
    values = sorted(set(sequences))
    lines = [
        "// Generated from Unicode emoji 15.1 emoji-test.txt; keep sorted.\n",
        "pub(crate) const OFFICIAL_EMOJI_SEQUENCES: &[&str] = &[\n",
    ]
    lines.extend(
        f'    "{value.replace(chr(92), chr(92) * 2).replace(chr(34), chr(92) + chr(34))}",\n'
        for value in values
    )
    lines.append("];\n")
    return "".join(lines)


def parse_runtime_sequence_table(text: str) -> list[str]:
    """Parse the generated Rust string table for consistency tests."""
    return re.findall(r'^    "((?:[^"\\]|\\.)*)",$', text, re.MULTILINE)


def parse_cldr_annotations(text: str) -> list[tuple[str, bool, str]]:
    """Return `(emoji, is_short_name, word)` records in CLDR document order."""
    try:
        root = ET.fromstring(text)
    except ET.ParseError as error:
        raise EmojiResourceError(f"invalid CLDR XML: {error}") from error

    records: list[tuple[str, bool, str]] = []
    for element in root.iter():
        if element.tag.rsplit("}", 1)[-1] != "annotation":
            continue
        emoji = element.attrib.get("cp", "").strip()
        word = " ".join((element.text or "").split())
        if not emoji or not word:
            continue
        if element.attrib.get("type") == "tts":
            records.append((emoji, True, word))
            continue
        records.extend((emoji, False, item.strip()) for item in word.split("|") if item.strip())
    return records


def _codepoint_key(emoji: str) -> tuple[int, ...]:
    return tuple(ord(character) for character in emoji)


def _source_word(word: str, language: str) -> str:
    return word.casefold() if language == "en" else word


def _read_overrides(path: Path, emoji_set: set[str]) -> dict[str, str]:
    if not path.exists():
        raise EmojiResourceError(f"override file not found: {path}")
    result: dict[str, str] = {}
    for line_number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        fields = line.split("\t")
        if len(fields) != 2 or not fields[0].strip() or not fields[1].strip():
            raise EmojiResourceError(f"invalid override row at line {line_number}: empty field")
        word = fields[0].strip().casefold()
        emoji = fields[1].strip()
        if word in result:
            raise EmojiResourceError(f"duplicate override word at line {line_number}: {word}")
        if emoji not in emoji_set:
            raise EmojiResourceError(f"override emoji is not fully-qualified: {emoji}")
        result[word] = emoji
    return result


def build_rows(unicode_dir: Path, overrides_path: Path) -> tuple[list[str], dict[str, str]]:
    """Build sorted `word<TAB>emoji` rows and source SHA-256 values."""
    paths = {name: unicode_dir / name for name in SOURCE_FILES}
    missing = [str(path) for path in paths.values() if not path.exists()]
    if missing:
        raise FileNotFoundError(", ".join(missing))

    source_hashes = {name: sha256(path) for name, path in paths.items()}
    for name, (_, expected) in SOURCE_FILES.items():
        if source_hashes[name] != expected:
            raise EmojiResourceError(
                f"SHA-256 mismatch for {name}: expected {expected}, got {source_hashes[name]}"
            )

    emoji_set = parse_emoji_test(paths["emoji-test.txt"].read_text(encoding="utf-8"))
    candidates: defaultdict[str, list[tuple[bool, int, tuple[int, ...], str]]] = defaultdict(list)
    annotation_order = 0
    for language, name in (("zh", "cldr-zh.xml"), ("en", "cldr-en.xml")):
        records = parse_cldr_annotations(paths[name].read_text(encoding="utf-8"))
        for emoji, is_short_name, word in records:
            annotation_order += 1
            if emoji not in emoji_set:
                continue
            candidates[_source_word(word, language)].append(
                (is_short_name, annotation_order, _codepoint_key(emoji), emoji)
            )

    result = {
        word: min(values, key=lambda item: (not item[0], item[1], item[2]))[3]
        for word, values in candidates.items()
    }
    result.update(_read_overrides(overrides_path, emoji_set))
    rows = [f"{word}\t{result[word]}" for word in sorted(result, key=lambda value: value.encode())]
    validate_resource_rows(rows, emoji_set)
    return rows, source_hashes


def validate_resource_rows(rows: Iterable[str], official_sequences: set[str] | None = None) -> None:
    """Validate the encoded resource against the runtime loading contract."""
    values = list(rows)
    if not values:
        raise EmojiResourceError("emoji resource must contain at least one row")
    if len(values) > MAX_EMOJI_ENTRIES:
        raise EmojiResourceError(f"emoji resource contains more than {MAX_EMOJI_ENTRIES} entries")
    previous_key: bytes | None = None
    seen: set[str] = set()
    for line_number, row in enumerate(values, 2):
        fields = row.split("\t")
        if len(fields) != 2:
            raise EmojiResourceError(f"line {line_number}: resource row must contain exactly two fields")
        word, value = fields
        if not word or not value:
            raise EmojiResourceError(f"line {line_number}: resource row has an empty field")
        word_bytes = word.encode("utf-8")
        value_bytes = value.encode("utf-8")
        if len(word_bytes) > MAX_EMOJI_WORD_BYTES:
            raise EmojiResourceError(
                f"line {line_number}: word exceeds {MAX_EMOJI_WORD_BYTES} bytes"
            )
        if len(value_bytes) > MAX_EMOJI_BYTES:
            raise EmojiResourceError(
                f"line {line_number}: emoji exceeds {MAX_EMOJI_BYTES} bytes"
            )
        if official_sequences is not None and value not in official_sequences:
            raise EmojiResourceError(f"line {line_number}: emoji is not fully-qualified: {value}")
        if word in seen:
            raise EmojiResourceError(f"line {line_number}: duplicate word: {word}")
        if previous_key is not None and word_bytes <= previous_key:
            raise EmojiResourceError(f"line {line_number}: words must be sorted uniquely")
        seen.add(word)
        previous_key = word_bytes
    resource_text = RESOURCE_HEADER + "\n" + "\n".join(values) + "\n"
    encoded_size = len(resource_text.encode("utf-8"))
    if encoded_size > MAX_EMOJI_FILE_BYTES:
        raise EmojiResourceError(
            f"emoji resource is {encoded_size} bytes, over the {MAX_EMOJI_FILE_BYTES}-byte limit"
        )


def _license_text() -> str:
    path = Path(__file__).resolve().parents[4] / "assets/licenses/unicode/LICENSE"
    return path.read_text(encoding="utf-8").rstrip()


def render_notice(source_hashes: dict[str, str], overrides_path: Path) -> str:
    lines = [
        "Lingxi emoji annotations",
        "",
        "Generated from Unicode CLDR release-47 annotations and Unicode emoji 15.1 emoji-test.txt.",
        "Source SHA-256:",
    ]
    lines.extend(f"- {name}: {source_hashes[name]}" for name in SOURCE_FILES)
    lines.extend(
        [
            f"- emoji-overrides.tsv: {sha256(overrides_path)}",
            "",
            "==== unicode ====",
            "",
            _license_text(),
            "",
        ]
    )
    return "\n".join(lines)


def _temporary_path(path: Path) -> Path:
    return path.with_name(f".{path.name}.tmp")


def _remove_pair(out: Path, notice: Path) -> None:
    for path in (out, notice, _temporary_path(out), _temporary_path(notice)):
        path.unlink(missing_ok=True)


def _write_temp(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def _commit_pair(out: Path, notice: Path, resource_text: str, notice_text: str) -> None:
    out_temp = _temporary_path(out)
    notice_temp = _temporary_path(notice)
    try:
        _remove_pair(out, notice)
        _write_temp(notice_temp, notice_text)
        _write_temp(out_temp, resource_text)
        os.replace(notice_temp, notice)
        os.replace(out_temp, out)
    except OSError as error:
        _remove_pair(out, notice)
        raise EmojiResourceError(f"failed to write emoji resource pair: {error}") from error


def convert(
    raw: Path,
    overrides_path: Path,
    out: Path,
    notice: Path,
    search_aliases: Path | None = None,
    symbols: Path | None = None,
    search_out: Path | None = None,
) -> int:
    """Generate a resource pair, or remove any unusable stale pair on failure."""
    try:
        if any(value is not None for value in (search_aliases, symbols, search_out)) and not all(
            value is not None for value in (search_aliases, symbols, search_out)
        ):
            raise EmojiResourceError("search aliases, symbols and output must be supplied together")
        rows, source_hashes = build_rows(raw / UNICODE_DIR, overrides_path)
        resource_text = RESOURCE_HEADER + "\n" + "\n".join(rows) + "\n"
        search_text = None
        if search_aliases is not None and symbols is not None and search_out is not None:
            search_text = render_search_resource(build_search_rows(raw / UNICODE_DIR, search_aliases, symbols))
            source_hashes = {**source_hashes, "search-aliases.tsv": sha256(search_aliases), "symbols.tsv": sha256(symbols)}
        notice_text = render_notice(source_hashes, overrides_path)
        if search_text is not None and search_out is not None:
            _write_temp(_temporary_path(search_out), search_text)
        _commit_pair(out, notice, resource_text, notice_text)
        if search_text is not None and search_out is not None:
            os.replace(_temporary_path(search_out), search_out)
        return 0
    except (EmojiResourceError, OSError, UnicodeError) as error:
        _remove_pair(out, notice)
        if search_out is not None:
            search_out.unlink(missing_ok=True)
            _temporary_path(search_out).unlink(missing_ok=True)
        normalized = error if isinstance(error, EmojiResourceError) else EmojiResourceError(
            f"emoji resource generation failed: {error}"
        )
        print(f"error: {normalized}", file=sys.stderr)
        return 1



def download_sources(raw: Path) -> None:
    directory = raw / UNICODE_DIR
    try:
        directory.mkdir(parents=True, exist_ok=True)
    except (OSError, UnicodeError) as error:
        raise EmojiResourceError(f"failed to prepare emoji download directory: {error}") from error
    for name, (url, expected) in SOURCE_FILES.items():
        destination = directory / name
        try:
            cached_matches = destination.exists() and sha256(destination) == expected
        except (OSError, UnicodeError) as error:
            raise EmojiResourceError(f"failed to inspect cached emoji source {name}: {error}") from error
        if cached_matches:
            continue
        temporary = destination.with_suffix(destination.suffix + ".tmp")
        try:
            with urllib.request.urlopen(url, timeout=DOWNLOAD_TIMEOUT_SECONDS) as response:
                with temporary.open("wb") as output:
                    total = 0
                    while chunk := response.read(DOWNLOAD_CHUNK_BYTES):
                        total += len(chunk)
                        if total > MAX_DOWNLOAD_BYTES:
                            raise EmojiResourceError(
                                f"download for {name} is over the {MAX_DOWNLOAD_BYTES}-byte limit"
                            )
                        output.write(chunk)
            actual = sha256(temporary)
            if actual != expected:
                raise EmojiResourceError(
                    f"SHA-256 mismatch after download for {name}: expected {expected}, got {actual}"
                )
            temporary.replace(destination)
        except EmojiResourceError:
            temporary.unlink(missing_ok=True)
            raise
        except (OSError, urllib.error.URLError, TimeoutError) as error:
            temporary.unlink(missing_ok=True)
            raise EmojiResourceError(f"failed to download {name}: {error}") from error



def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="emoji")
    parser.add_argument("--raw", type=Path, required=True)
    parser.add_argument("--overrides", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--notice", type=Path, required=True)
    parser.add_argument("--search-aliases", type=Path)
    parser.add_argument("--symbols", type=Path)
    parser.add_argument("--search-out", type=Path)
    parser.add_argument("--download", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.download:
            download_sources(args.raw)
        return convert(
            args.raw, args.overrides, args.out, args.notice,
            args.search_aliases, args.symbols, args.search_out,
        )
    except EmojiResourceError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
