"""sources.toml：所有外部数据的固定版本。"""

from __future__ import annotations

import tomllib
from dataclasses import dataclass
from pathlib import Path

KINDS = ("hf", "git")


@dataclass(frozen=True)
class Source:
    name: str
    kind: str
    repo_or_url: str
    revision: str
    files: tuple[str, ...]
    license: str


def load_sources(path: Path) -> list[Source]:
    data = tomllib.loads(Path(path).read_text(encoding="utf-8"))
    sources = []
    for name, entry in data.items():
        kind = entry["kind"]
        if kind not in KINDS:
            raise ValueError(f"{name}: unknown kind {kind!r}, expected one of {KINDS}")
        sources.append(
            Source(
                name=name,
                kind=kind,
                repo_or_url=entry["repo"] if kind == "hf" else entry["url"],
                revision=entry["revision"],
                files=tuple(entry["files"]),
                license=entry["license"],
            )
        )
    return sources
