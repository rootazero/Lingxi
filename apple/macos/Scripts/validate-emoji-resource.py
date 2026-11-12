#!/usr/bin/env python3
"""Validate the emoji TSV against the runtime's committed Unicode contract."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

RESOURCE_HEADER = "# lingxi-emoji-resource-v1 word emoji"
MAX_EMOJI_FILE_BYTES = 8 * 1024 * 1024
MAX_EMOJI_ENTRIES = 200_000
MAX_EMOJI_WORD_BYTES = 256
MAX_EMOJI_BYTES = 64
EXPECTED_OFFICIAL_SEQUENCE_COUNT = 3773
OFFICIAL_ROW = re.compile(r'^    "((?:[^"\\]|\\.)*)",$')


def error(message: str) -> int:
    print(f"emoji resource invalid: {message}", file=sys.stderr)
    return 1


def load_official_sequences(repo_root: Path) -> set[str]:
    path = repo_root / "core/crates/engine/src/emoji/official.rs"
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError) as exc:
        raise ValueError(f"cannot read official emoji sequence table: {path}: {exc}") from exc

    values: list[str] = []
    for line in text.splitlines():
        match = OFFICIAL_ROW.match(line)
        if match is None:
            continue
        try:
            values.append(json.loads(f'"{match.group(1)}"'))
        except json.JSONDecodeError as exc:
            raise ValueError(f"invalid official emoji sequence table row: {line}") from exc
    if not values:
        raise ValueError("official emoji sequence table is empty")
    if len(values) != EXPECTED_OFFICIAL_SEQUENCE_COUNT:
        raise ValueError(
            f"official emoji sequence table has {len(values)} rows; "
            f"expected {EXPECTED_OFFICIAL_SEQUENCE_COUNT}"
        )
    if len(values) != len(set(values)):
        raise ValueError("official emoji sequence table contains duplicate rows")
    if values != sorted(values):
        raise ValueError("official emoji sequence table is not sorted")
    if "= &[" not in text or "];" not in text:
        raise ValueError("official emoji sequence table has unexpected formatting")
    body = text.split("= &[", 1)[1].rsplit("];", 1)[0]
    rendered = "\n" + "".join(
        f"    {json.dumps(value, ensure_ascii=False)},\n" for value in values
    )
    if body != rendered:
        raise ValueError("official emoji sequence table formatting does not match parsed rows")
    return set(values)


def validate(resource: Path, repo_root: Path, limits: dict[str, int]) -> None:
    try:
        raw = resource.read_bytes()
    except OSError as exc:
        raise ValueError(f"cannot read {resource}: {exc}") from exc
    if not raw:
        raise ValueError(f"{resource.name} is empty")
    if len(raw) > limits["file"]:
        raise ValueError(f"file is {len(raw)} bytes, over the {limits['file']}-byte limit")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"file is not valid UTF-8: {exc}") from exc

    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    if not lines or lines[0] != RESOURCE_HEADER:
        raise ValueError("header must be exactly '# lingxi-emoji-resource-v1 word emoji'")
    rows = lines[1:]
    if not rows:
        raise ValueError("emoji resource must contain at least one row")
    if len(rows) > limits["rows"]:
        raise ValueError(f"resource contains more than {limits['rows']} entries")
    official = load_official_sequences(repo_root)
    previous_key: bytes | None = None
    seen: set[str] = set()
    for line_number, row in enumerate(rows, 2):
        fields = row.split("\t")
        if len(fields) != 2:
            raise ValueError(f"line {line_number}: row must contain exactly two tab-separated fields")
        word, emoji = fields
        if not word or not emoji:
            raise ValueError(f"line {line_number}: row has an empty field")
        word_bytes = word.encode("utf-8")
        emoji_bytes = emoji.encode("utf-8")
        if len(word_bytes) > limits["word"]:
            raise ValueError(f"line {line_number}: word exceeds {limits['word']} bytes")
        if len(emoji_bytes) > limits["emoji"]:
            raise ValueError(f"line {line_number}: emoji exceeds {limits['emoji']} bytes")
        if emoji not in official:
            raise ValueError(f"line {line_number}: emoji is not an official fully-qualified sequence: {emoji}")
        if word in seen:
            raise ValueError(f"line {line_number}: duplicate word: {word}")
        if previous_key is not None and word_bytes <= previous_key:
            raise ValueError(f"line {line_number}: words must be sorted uniquely by UTF-8 bytes")
        seen.add(word)
        previous_key = word_bytes


def validate_search(resource: Path, repo_root: Path) -> None:
    try:
        if resource.stat().st_size > MAX_EMOJI_FILE_BYTES:
            raise ValueError("search resource exceeds 8 MiB")
        lines = resource.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeError) as exc:
        raise ValueError(f"cannot read UTF-8 search resource: {exc}") from exc
    if not lines or lines[0] != "# lingxi-emoji-search-resource-v1 id category zh en aliases text":
        raise ValueError("search resource header is invalid")
    rows = [row for row in lines[1:] if row and not row.startswith("#")]
    if not rows or len(rows) > MAX_EMOJI_ENTRIES:
        raise ValueError("search resource must have 1..200000 rows")
    official = load_official_sequences(repo_root)
    previous = None
    for number, row in enumerate(rows, 2):
        fields = row.split("\t")
        if len(fields) != 6:
            raise ValueError(f"line {number}: expected six tab-separated fields")
        item_id, category, zh, en, aliases, text = fields
        if not item_id or not category or not text:
            raise ValueError(f"line {number}: id, category and text are required")
        if any(len(field.encode("utf-8")) > 512 for field in fields):
            raise ValueError(f"line {number}: search field exceeds 512 bytes")
        if previous is not None and item_id <= previous:
            raise ValueError(f"line {number}: search IDs must be sorted uniquely")
        if category == "emoji" and text not in official:
            raise ValueError(f"line {number}: emoji is not an official fully-qualified sequence")
        previous = item_id


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--resource", type=Path, required=True)
    parser.add_argument("--repo-root", type=Path, required=True)
    parser.add_argument("--search", action="store_true")
    parser.add_argument("--max-file-bytes", type=int, default=MAX_EMOJI_FILE_BYTES)
    parser.add_argument("--max-rows", type=int, default=MAX_EMOJI_ENTRIES)
    parser.add_argument("--max-word-bytes", type=int, default=MAX_EMOJI_WORD_BYTES)
    parser.add_argument("--max-emoji-bytes", type=int, default=MAX_EMOJI_BYTES)
    args = parser.parse_args()
    try:
        if args.search:
            validate_search(args.resource, args.repo_root)
            return 0
        validate(
            args.resource,
            args.repo_root,
            {
                "file": args.max_file_bytes,
                "rows": args.max_rows,
                "word": args.max_word_bytes,
                "emoji": args.max_emoji_bytes,
            },
        )
    except ValueError as exc:
        return error(str(exc))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
