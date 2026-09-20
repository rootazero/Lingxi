"""命令行入口：download / clean-wiki / clean-lccc / heldout。"""

from __future__ import annotations

import argparse
from pathlib import Path

from .clean import clean, iter_lccc_texts, iter_wiki_texts, opencc_t2s
from .download import download_all
from .heldout import split
from .sources import load_sources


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
    elif args.command == "clean-wiki":
        paths = sorted((args.raw / "wikipedia").rglob("*.parquet"))
        stats = clean(iter_wiki_texts(paths, args.limit), args.out, opencc_t2s())
        print(f"wiki: {stats}")
    elif args.command == "clean-lccc":
        paths = sorted((args.raw / "lccc").glob("*.jsonl.gz"))
        stats = clean(iter_lccc_texts(paths, args.limit), args.out, opencc_t2s())
        print(f"lccc: {stats}")
    elif args.command == "heldout":
        print(f"heldout: {split(args.input, args.train, args.heldout, args.cap)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
