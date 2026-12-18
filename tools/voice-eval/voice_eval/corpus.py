"""Read-aloud prompts with category and annotations (`corpus.jsonl`)."""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path

DEFAULT = Path(__file__).resolve().parents[1] / "corpus.jsonl"

# First batch of the scenario table in the session prompt (full set is larger).
QUOTA = {
    "daily": 40,
    "mixed": 40,
    "dev": 20,
    "names": 20,
    "numbers": 20,
    "accent": 20,
    "noise": 20,
    "long": 20,
}


@dataclass(frozen=True)
class Item:
    id: str
    category: str
    text: str
    # Numbers in normalized Arabic form (see metrics.normalize_numbers).
    numbers: list[str] = field(default_factory=list)
    # Proper nouns and technical terms, exactly as they appear in `text`.
    entities: list[str] = field(default_factory=list)


def load(path: Path = DEFAULT) -> list[Item]:
    items = []
    for line_no, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        raw = json.loads(line)
        if raw.get("category") not in QUOTA:
            raise ValueError(f"line {line_no}: unknown category {raw.get('category')!r}")
        items.append(
            Item(
                id=raw["id"],
                category=raw["category"],
                text=raw["text"],
                numbers=list(raw.get("numbers", [])),
                entities=list(raw.get("entities", [])),
            )
        )
    return items
