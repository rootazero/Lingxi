"""sources.toml：所有外部数据的固定版本。"""

from __future__ import annotations

import tomllib
from dataclasses import dataclass
from pathlib import Path

KINDS = ("hf", "git", "raw")


@dataclass(frozen=True)
class Source:
    name: str
    kind: str
    repo_or_url: str
    revision: str = ""
    files: tuple[str, ...] = ()
    license: str = ""
    sha256: tuple[tuple[str, str], ...] = ()

    def digest_of(self, filename: str) -> str | None:
        """返回某个文件的 sha256 摘要；没有登记则返回 None。"""
        for name, digest in self.sha256:
            if name == filename:
                return digest
        return None


def load_sources(path: Path) -> list[Source]:
    data = tomllib.loads(Path(path).read_text(encoding="utf-8"))
    sources = []
    for name, entry in data.items():
        kind = entry["kind"]
        if kind not in KINDS:
            raise ValueError(f"{name}: unknown kind {kind!r}, expected one of {KINDS}")
        if kind == "hf":
            repo_or_url = entry["repo"]
            files = tuple(entry["files"])
            if not files:
                raise ValueError(f"{name}: kind 'hf' needs a non-empty files list")
        else:
            repo_or_url = entry["url"]
            files = tuple(entry.get("files", ()))
        revision = entry.get("revision", "")
        if kind in ("hf", "git") and not revision:
            raise ValueError(f"{name}: kind {kind!r} needs a pinned revision")
        sources.append(
            Source(
                name=name,
                kind=kind,
                repo_or_url=repo_or_url,
                revision=revision,
                files=files,
                license=entry["license"],
                sha256=_sha256_entries(entry),
            )
        )
    return sources


def _sha256_entries(entry: dict) -> tuple[tuple[str, str], ...]:
    """读取可选的 sha256 校验表：文件名 -> 十六进制摘要。"""
    table = entry.get("sha256") or {}
    return tuple(sorted((str(key), str(value).lower()) for key, value in table.items()))
