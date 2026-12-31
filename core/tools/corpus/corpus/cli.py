"""命令行入口：download / clean-wiki / clean-lccc / clean-web / heldout / lexicon / check-policy。"""

from __future__ import annotations

import argparse
import sys
from collections.abc import Callable, Iterable, Iterator
from pathlib import Path

from . import policy
from .clean import clean, iter_lccc_texts, iter_wiki_texts, opencc_t2s
from .download import download_all
from .heldout import split
from .lexicon import discover, emoji, english, extensions, thuocl, wanxiang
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


def _run_lexicon_thuocl(raw: Path, out: Path, report: Path | None) -> int:
    """把 THUOCL 原始文件转成去重分类的 TSV；找不到输入文件则报错退出，不产出文件。"""
    if not thuocl.find_files(raw):
        directory = raw / "thuocl" / "data"
        print(
            f"error: no THUOCL_*.txt files under {directory} — run `download` first",
            file=sys.stderr,
        )
        return 1
    stats = thuocl.convert(raw, out, report)
    print(f"thuocl: {stats}")
    return 0


#: CC-CEDICT 原始文件（相对 --raw）；CEDICT 扩展词库登记进注册表前，sources.toml 暂不收录，需手动放到此路径。
CEDICT_FILE = ("cedict", "cedict_1_0_ts_utf-8_mdbg.txt.gz")


def _run_lexicon_cedict(raw: Path, base_vocab: Path, out: Path) -> int:
    """CC-CEDICT → import-tsv 三列；缺输入则报错退出，不产出文件。"""
    path = raw.joinpath(*CEDICT_FILE)
    if not path.is_file():
        print(f"error: missing {path} — run `download` first", file=sys.stderr)
        return 1
    rows = extensions.cedict_rows(extensions.iter_cedict_lines(path), extensions.BaseVocab.load(base_vocab))
    extensions.write_rows(rows, out)
    print(f"cedict: {len(rows)} rows")
    return 0


def _run_lexicon_wiki_titles(raw: Path, base_vocab: Path, out: Path, min_article_chars: int) -> int:
    """中文维基条目名 → import-tsv 三列；缺输入则报错退出，不产出文件。"""
    directory = raw / "wikipedia"
    paths = sorted(directory.rglob("*.parquet"))
    if not paths:
        print(f"error: no *.parquet files under {directory} — run `download` first", file=sys.stderr)
        return 1
    rows = extensions.wiki_title_rows(
        extensions.iter_wiki_articles(paths),
        extensions.BaseVocab.load(base_vocab),
        opencc_t2s(),
        min_article_chars,
    )
    extensions.write_rows(rows, out)
    print(f"wiki-titles: {len(rows)} rows")
    return 0


def _run_lexicon_english(
    raw: Path,
    out: Path,
    typos_out: Path | None,
    report: Path | None,
    resource_format: str,
) -> int:
    """把英文词表来源转成去重分类的词表；全部来源缺失或资源违反加载契约则报错退出。"""
    missing = english.missing_sources(raw)
    if len(missing) == 3:
        print(
            f"error: no english word list sources under {raw} — run `download` first",
            file=sys.stderr,
        )
        return 1
    if missing:
        print(f"warning: missing english sources: {', '.join(missing)}", file=sys.stderr)
    try:
        stats = english.convert(raw, out, typos_out, report, resource_format=resource_format)
    except english.EnglishResourceError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"english: {stats}")
    return 0


def _run_lexicon_emoji(
    raw: Path,
    overrides: Path,
    out: Path,
    notice: Path,
    download: bool,
    search_aliases: Path | None = None,
    symbols: Path | None = None,
    search_out: Path | None = None,
) -> int:
    """把 Unicode CLDR 标注转成确定性的 emoji 词表；下载仅由 --download 显式触发。"""
    try:
        if download:
            emoji.download_sources(raw)
        status = emoji.convert(raw, overrides, out, notice, search_aliases, symbols, search_out)
    except emoji.EmojiResourceError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    if status == 0:
        print(f"emoji: {out}")
    return status


def _run_lexicon_wanxiang(raw: Path, out: Path, report: Path | None, file_set: str = "base") -> int:
    """清洗 rime-wanxiang 的一组白名单词表；缺文件则报错退出，不产出文件。"""
    names = wanxiang.FILE_SETS[file_set]
    missing = wanxiang.missing_files(raw, names)
    if missing:
        directory = raw.joinpath(*wanxiang.DICT_DIR)
        print(
            f"error: missing {', '.join(missing)} under {directory} — run `download` first",
            file=sys.stderr,
        )
        return 1
    stats = wanxiang.convert(raw, out, report, names)
    print(f"wanxiang: {stats}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="corpus")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("download")
    p.add_argument("--sources", type=Path, required=True)
    p.add_argument("--raw", type=Path, required=True)

    for name in ("clean-wiki", "clean-lccc", "clean-web"):
        p = sub.add_parser(name)
        p.add_argument("--raw", type=Path, required=True)
        p.add_argument("--out", type=Path, required=True)
        p.add_argument("--limit", type=int, default=None)

    p = sub.add_parser("heldout")
    p.add_argument("--input", type=Path, required=True)
    p.add_argument("--train", type=Path, required=True)
    p.add_argument("--heldout", type=Path, required=True)
    p.add_argument("--cap", type=int, default=20000)

    p = sub.add_parser("lexicon")
    lex = p.add_subparsers(dest="lexicon_command", required=True)

    p = lex.add_parser("discover")
    p.add_argument("--data", type=Path, required=True)
    p.add_argument("--samples", type=Path, required=True)
    p.add_argument("--manifest", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--min-documents", type=int, default=2)

    p = lex.add_parser("thuocl")
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--report", type=Path, default=None)

    p = lex.add_parser("english")
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--typos-out", type=Path, default=None)
    p.add_argument("--report", type=Path, default=None)
    p.add_argument(
        "--format",
        dest="resource_format",
        choices=english.RESOURCE_FORMATS,
        default=english.RESOURCE_FORMAT_V2,
        help=(
            "资源格式：v2 = english-resource-v2 带版本头六列（默认）；"
            "v1 = 历史两列布局（只用于对照旧解析器）"
        ),
    )

    p = lex.add_parser("emoji")
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--overrides", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--notice", type=Path, required=True)
    p.add_argument("--download", action="store_true")
    p.add_argument("--search-aliases", type=Path)
    p.add_argument("--symbols", type=Path)
    p.add_argument("--search-out", type=Path)

    p = lex.add_parser("wanxiang")
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--report", type=Path, default=None)
    p.add_argument("--set", dest="file_set", choices=sorted(wanxiang.FILE_SETS), default="base")

    p = lex.add_parser("cedict")
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--base-vocab", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)

    p = lex.add_parser("wiki-titles")
    p.add_argument("--raw", type=Path, required=True)
    p.add_argument("--base-vocab", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--min-article-chars", type=int, default=extensions.WIKI_MIN_ARTICLE_CHARS)

    p = sub.add_parser("check-policy")
    p.add_argument("--core-dir", type=Path, default=None)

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
    if args.command == "clean-web":
        # FineWeb-2 shards share the Wikipedia parquet layout (a `text` column).
        return _run_clean(
            args.raw,
            args.out,
            args.limit,
            subdir="fineweb-2",
            pattern="*.parquet",
            recursive=True,
            iter_texts=iter_wiki_texts,
            label="web",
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
    if args.command == "lexicon":
        if args.lexicon_command == "discover":
            try:
                discover.run(args.data, args.samples, args.manifest, args.out, args.min_documents)
            except (OSError, ValueError, KeyError) as error:
                print(f"error: {error}", file=sys.stderr)
                return 1
            return 0
        if args.lexicon_command == "thuocl":
            return _run_lexicon_thuocl(args.raw, args.out, args.report)
        if args.lexicon_command == "english":
            return _run_lexicon_english(
                args.raw, args.out, args.typos_out, args.report, args.resource_format
            )
        if args.lexicon_command == "emoji":
            return _run_lexicon_emoji(
                args.raw, args.overrides, args.out, args.notice, args.download,
                args.search_aliases, args.symbols, args.search_out,
            )
        if args.lexicon_command == "wanxiang":
            return _run_lexicon_wanxiang(args.raw, args.out, args.report, args.file_set)
        if args.lexicon_command == "cedict":
            return _run_lexicon_cedict(args.raw, args.base_vocab, args.out)
        if args.lexicon_command == "wiki-titles":
            return _run_lexicon_wiki_titles(args.raw, args.base_vocab, args.out, args.min_article_chars)
        return 1  # 防御性分支：argparse 的子命令是 required 的，实际不可达
    if args.command == "check-policy":
        argv = ["--core-dir", str(args.core_dir)] if args.core_dir is not None else []
        return policy.main(argv)
    return 1  # 防御性分支：argparse 的子命令是 required 的，实际不可达


if __name__ == "__main__":
    raise SystemExit(main())
