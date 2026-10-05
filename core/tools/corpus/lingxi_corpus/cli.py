"""命令行入口：download / clean-wiki / clean-lccc / heldout。"""

from __future__ import annotations

import argparse
import sys
from collections.abc import Callable, Iterable, Iterator
from pathlib import Path

from .clean import clean, iter_lccc_texts, iter_wiki_texts, opencc_t2s
from .download import download_all
from .heldout import split
from .sources import load_sources


def _run_clean(
    raw: Path,
    out: Path,
    limit: int | None,
    *,
    subdir: str,
    pattern: str,
    recursive: bool,
    iter_texts: Callable[[Iterable[Path], int | None], Iterator[str]],
    label: str,
) -> int:
    """解析 raw/<subdir> 下匹配 pattern 的输入文件并清洗；找不到文件则报错退出，不产出文件。"""
    directory = raw / subdir
    paths = sorted(directory.rglob(pattern) if recursive else directory.glob(pattern))
    if not paths:
        print(
            f"error: no {pattern} files under {directory} — run `download` first",
            file=sys.stderr,
        )
        return 1
    stats = clean(iter_texts(paths, limit), out, opencc_t2s())
    print(f"{label}: {stats}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="lingxi-corpus")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("download")
    p.add_argument("--sources", type=Path, required=True)
    p.add_argument("--raw", type=Path, required=True)

    for name in ("clean-wiki", "clean-lccc"):
        p = sub.add_parser(name)
        p.add_argument("--raw", type=Path, required=True)
        p.add_argument("--out", type=Path, required=True)
        p.add_argument("--limit", type=int, default=None)

    p = sub.add_parser("heldout")
    p.add_argument("--input", type=Path, required=True)
    p.add_argument("--train", type=Path, required=True)
    p.add_argument("--heldout", type=Path, required=True)
    p.add_argument("--cap", type=int, default=20000)

    args = parser.parse_args(argv)
    if args.command == "download":
        download_all(load_sources(args.sources), args.raw)
        return 0
    if args.command == "clean-wiki":
        return _run_clean(
            args.raw,
            args.out,
            args.limit,
            subdir="wikipedia",
            pattern="*.parquet",
            recursive=True,
            iter_texts=iter_wiki_texts,
            label="wiki",
        )
    if args.command == "clean-lccc":
        return _run_clean(
            args.raw,
            args.out,
            args.limit,
            subdir="lccc",
            pattern="*.jsonl.gz",
            recursive=False,
            iter_texts=iter_lccc_texts,
            label="lccc",
        )
    if args.command == "heldout":
        if not args.input.exists():
            print(f"error: input file not found: {args.input}", file=sys.stderr)
            return 1
        print(f"heldout: {split(args.input, args.train, args.heldout, args.cap)}")
        return 0
    return 1  # 防御性分支：argparse 的子命令是 required 的，实际不可达


if __name__ == "__main__":
    raise SystemExit(main())
