#!/usr/bin/env python3
"""Build Lingxi auxiliary code tables from the pinned rime-wanxiang aux_code.csv.

The generator is deterministic: the same pinned source file always yields the
same table bytes, so the registered per-scheme record counts and SHA-256
digests in ``SCHEMES`` act as drift detectors.

Release mode (``--mode release``) only emits the schemes whose licence has
been cleared for redistribution. Local mode (``--mode local``) emits every
registered scheme for the user's own machine, always marked ``user_import``
and always prefixed with ``local-`` so it can never be confused with an
official table.

Standard library only.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import shutil
import tempfile
from pathlib import Path
from typing import Dict, List, Tuple

import verify_manifest

# Pinned upstream source: rime-wanxiang @ fd18632ccd29d2356731aa7070169f08666f1c20
SOURCE_REPO = "https://github.com/amzxyz/rime-wanxiang"
SOURCE_COMMIT = "fd18632ccd29d2356731aa7070169f08666f1c20"
SOURCE_FILE = "custom/aux_code.csv"
SOURCE_SHA256 = "7c53eb354fc1fc4fb7a7b87a9aea0c6204346234ed70bb36375957f80c8c7131"

# The 墨奇 code scheme itself is published by gaboolic under the MIT licence.
MOQI_REPO = "https://github.com/gaboolic/moqima-tables"
MOQI_COMMIT = "405a7ca94886f265a00df45dcac2fed245b5bbe1"

LICENSES = Path(__file__).resolve().parents[2] / "assets" / "licenses"

# A cell may hold several codes separated by ASCII comma, fullwidth ｜ or "|".
CELL_SEPARATORS = re.compile(r"[,\uff5c|]")
# A segment is valid only when the WHOLE stripped segment is
# "non-letters followed by exactly two trailing lowercase letters".
CODE_SEGMENT = re.compile(r"[^a-z]*[a-z]{2}")

STATUS_RELEASABLE = "可发布"
STATUS_PENDING = "待授权"

# Registered schemes. ``column`` is the header cell in aux_code.csv that holds
# the scheme; the remaining fields are the pinned expectations that turn a
# silent upstream change into a build failure.
SCHEMES: Dict[str, Dict[str, object]] = {
    "wanxiang": {
        "column": "万象",
        "display_name": "万象辅助码",
        "records": 46206,
        "invalid_segments": 0,
        "status": STATUS_RELEASABLE,
        "sha256": "9bfa52ef0bc70dfa6a9cde38a2bead1a857a9f34e25cdd4887b41285c6dfb733",
        "license_evidence": "rime-wanxiang:CC-BY-4.0",
        "attribution": "万象辅助码（取自万象仓库 aux_code.csv 的「万象」列）",
        "license_notice": (
            "CC-BY-4.0（万象仓库，见 core/assets/licenses/rime-wanxiang/LICENSE）"
        ),
        "license_sources": ("rime-wanxiang",),
    },
    "moqi": {
        "column": "墨奇",
        "display_name": "墨奇辅助码",
        "records": 46102,
        "invalid_segments": 0,
        "status": STATUS_RELEASABLE,
        "sha256": "e05537513edb370f52df6dd63703a5a0d3139dd845209082bdb0e3e9110ce454",
        "license_evidence": "rime-wanxiang:CC-BY-4.0;moqima-tables:MIT",
        "attribution": "墨奇辅助码（码表取自万象仓库「墨奇」列，码制出自墨奇码表仓库）",
        "license_notice": (
            "CC-BY-4.0（万象仓库，见 core/assets/licenses/rime-wanxiang/LICENSE）；"
            "MIT（墨奇码表仓库，见 core/assets/licenses/moqi/LICENSE）"
        ),
        "license_sources": ("rime-wanxiang", "moqi"),
    },
    "yehe": {
        "column": "野鹤",
        "display_name": "野鹤辅助码",
        "records": 46554,
        "invalid_segments": 4,
        "status": STATUS_PENDING,
        "sha256": "84c98a5ea99617f6130923d942411e4303e836723cc24e4e477de6c3a146d470",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "野鹤辅助码（取自万象仓库 aux_code.csv 的「野鹤」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
    "ziranma": {
        "column": "自然码",
        "display_name": "自然码辅助码",
        "records": 55965,
        "invalid_segments": 1,
        "status": STATUS_PENDING,
        "sha256": "c1ba4d3652309078b7332e13a00611cee832d433aecc411690e2c75edc8ebbe2",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "自然码辅助码（取自万象仓库 aux_code.csv 的「自然码」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
    "tiger": {
        "column": "虎码首末",
        "display_name": "虎码首末辅助码",
        "records": 43158,
        "invalid_segments": 13,
        "status": STATUS_PENDING,
        "sha256": "df848c8a666cff213479890d1cf5ffcf6faf8db4081ba7a53cf9d39cfa8cdc47",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "虎码首末辅助码（取自万象仓库 aux_code.csv 的「虎码首末」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
    "wubi-prefix2": {
        "column": "五笔前2",
        "display_name": "五笔前2辅助码",
        "records": 40815,
        "invalid_segments": 0,
        "status": STATUS_PENDING,
        "sha256": "7c31237b98c48c1a7eb963123948583e9b09b30479de64d3c45c5a8cb5f44906",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "五笔前2辅助码（取自万象仓库 aux_code.csv 的「五笔前2」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
    "hanxin": {
        "column": "汉心码",
        "display_name": "汉心码辅助码",
        "records": 8329,
        "invalid_segments": 0,
        "status": STATUS_PENDING,
        "sha256": "331b2ecf029b3f9a3196027233d5e01a98827c59c0309c97df1c0adba8570cf6",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "汉心码辅助码（取自万象仓库 aux_code.csv 的「汉心码」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
    "shouyou": {
        "column": "首右",
        "display_name": "首右辅助码",
        "records": 20888,
        "invalid_segments": 2,
        "status": STATUS_PENDING,
        "sha256": "0146c3057a40153c92bd89374f56953d18a8934d40fa93d22bf849938327a082",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "首右辅助码（取自万象仓库 aux_code.csv 的「首右」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
    "shouyou-plus": {
        "column": "首右Plus",
        "display_name": "首右Plus辅助码",
        "records": 8070,
        "invalid_segments": 0,
        "status": STATUS_PENDING,
        "sha256": "949703da7e0d1f7113f8a3d4b2d06937dbaa5decb9397f3ac1eff2f3276657d6",
        "license_evidence": "user_supplied_or_unknown",
        "attribution": "首右Plus辅助码（取自万象仓库 aux_code.csv 的「首右Plus」列）",
        "license_notice": "未取得授权依据，仅供本机导入使用，不得随官方版本分发",
    },
}

# Metadata files carry exactly the manifest fields the validator requires.
METADATA_FIELDS = tuple(sorted(verify_manifest.REQUIRED_FIELDS))

MODES = ("release", "local")


def releasable_schemes() -> List[str]:
    """Return the scheme ids cleared for official redistribution."""
    return [
        scheme_id
        for scheme_id, scheme in SCHEMES.items()
        if scheme["status"] == STATUS_RELEASABLE
    ]


def parse_cell(cell: str) -> Tuple[set, List[str]]:
    """Split one source cell into its codes and its unparsable segments.

    Returns ``(codes, invalid)`` where ``codes`` is the set of two-letter codes
    found in the cell and ``invalid`` lists the stripped segments that do not
    match the whole-segment rule.
    """
    codes: set = set()
    invalid: List[str] = []
    for raw in CELL_SEPARATORS.split(cell):
        segment = raw.strip()
        if not segment:
            continue
        if CODE_SEGMENT.fullmatch(segment):
            codes.add(segment[-2:])
        else:
            invalid.append(segment)
    return codes, invalid


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with Path(path).open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def collect(source: Path) -> Dict[str, Dict[str, object]]:
    """Parse the pinned CSV and describe every registered scheme.

    Each scheme maps to ``records`` (emitted table rows), ``invalid_segments``
    (unparsable segments), ``sha256`` (digest of the table bytes) and ``text``
    (the table itself).
    """
    source = Path(source)
    tables: Dict[str, Dict[str, object]] = {
        scheme_id: {
            "records": 0,
            "segments": 0,
            "invalid_segments": 0,
            "sha256": "",
            "text": "",
            "invalid": [],
        }
        for scheme_id in SCHEMES
    }
    pairs: Dict[str, set] = {scheme_id: set() for scheme_id in SCHEMES}

    with source.open("r", encoding="utf-8", newline="") as handle:
        reader = csv.reader(handle)
        try:
            header = next(reader)
        except StopIteration:
            raise ValueError(f"源文件为空: {source}")
        columns: Dict[str, int] = {}
        for scheme_id, scheme in SCHEMES.items():
            column = str(scheme["column"])
            if column not in header:
                raise ValueError(f"源文件缺少列「{column}」（方案 {scheme_id}）")
            columns[scheme_id] = header.index(column)

        for row in reader:
            if not row:
                continue
            text = row[0].strip()
            if not text:
                continue
            for scheme_id, index in columns.items():
                cell = row[index] if index < len(row) else ""
                codes, invalid = parse_cell(cell)
                tables[scheme_id]["segments"] += len(codes) + len(invalid)
                if invalid:
                    tables[scheme_id]["invalid"].extend(invalid)
                for code in codes:
                    pairs[scheme_id].add((text, code))

    for scheme_id, entries in pairs.items():
        text = "".join(f"{char}\t{code}\n" for char, code in sorted(entries))
        data = text.encode("utf-8")
        tables[scheme_id].update(
            {
                "records": len(entries),
                "invalid_segments": len(tables[scheme_id]["invalid"]),
                "sha256": sha256_bytes(data),
                "text": text,
            }
        )
    return tables


def _metadata(
    scheme_id: str,
    scheme: Dict[str, object],
    stats: Dict[str, object],
    mode: str,
) -> Dict[str, object]:
    table_id = scheme_id if mode == "release" else f"local-{scheme_id}"
    metadata = {
        "schema_version": 1,
        "id": table_id,
        "display_name": str(scheme["display_name"]),
        "format": "lingxi-aux-tsv-v1",
        "word_rule": "first_last",
        "table_sha256": str(stats["sha256"]),
        "source_kind": "bundled" if mode == "release" else "user_import",
        "source_name": f"rime-wanxiang {SOURCE_FILE}@{SOURCE_COMMIT}",
        "redistribution": "bundled_audited" if mode == "release" else "user_supplied",
        "license_evidence": str(scheme["license_evidence"]),
        "record_counts": {
            "read": int(stats["segments"]),
            "usable": int(stats["records"]),
            "skipped": int(stats["invalid_segments"]),
        },
    }
    return {field: metadata[field] for field in METADATA_FIELDS}


def _notice(scheme_id: str, scheme: Dict[str, object], stats: Dict[str, object]) -> str:
    lines = [
        f"辅助码表 {scheme_id}（{scheme['display_name']}）",
        "",
        f"方案归属：{scheme['attribution']}",
        "",
        f"来源仓库：{SOURCE_REPO}",
        f"固定提交：{SOURCE_COMMIT}",
        f"源文件：{SOURCE_FILE}",
        f"源文件 SHA-256：{SOURCE_SHA256}",
    ]
    if scheme_id == "moqi":
        lines += [
            "",
            f"码制出处：{MOQI_REPO}",
            f"固定提交：{MOQI_COMMIT}",
        ]
    lines += [
        "",
        f"许可：{scheme['license_notice']}",
        "",
        "所做转换：单元格按 , 、｜ 、| 拆分为多段，每段整体需匹配「非小写字母 + 末尾两个小写字母」，"
        "取末尾两个字母为码；同一单元格的多个码各成一行；结果按（文字，码）码点排序，"
        "每行「文字<TAB>码」，UTF-8 编码，无表头。",
        f"记录数：{stats['records']}",
        f"表 SHA-256：{stats['sha256']}",
    ]
    notice = "\n".join(lines) + "\n"
    # The published table travels without the repository, so the full texts go with it.
    for name in scheme["license_sources"]:
        notice += f"\n==== {name} ====\n\n" + (LICENSES / name / "LICENSE").read_text(encoding="utf-8")
    return notice


def _require_replaceable(output: Path, mode: str) -> None:
    """The output directory is replaced whole, so it may hold only what this mode generates."""
    if not output.exists():
        return
    if not output.is_dir():
        raise ValueError(f"输出路径不是目录: {output}")
    if mode == "release":
        generated = {
            name
            for scheme_id in SCHEMES
            for name in (f"{scheme_id}.tsv", f"{scheme_id}-metadata.json", f"NOTICE-{scheme_id}.txt")
        }
    else:
        generated = {f"local-{scheme_id}" for scheme_id in SCHEMES}
    foreign = sorted({entry.name for entry in output.iterdir()} - generated - {".DS_Store"})
    if foreign:
        raise ValueError(f"输出目录含有其他文件，拒绝覆盖，请换一个空目录: {output}（{'、'.join(foreign[:5])}）")


def build(source: Path, output: Path, mode: str) -> Dict[str, object]:
    """Generate the auxiliary tables for ``mode`` into ``output``.

    The build is staged in a temporary directory and only moved into place
    after every table and metadata file has been validated.
    """
    if mode not in MODES:
        raise ValueError(f"未知模式: {mode}")
    source = Path(source)
    output = Path(output)
    _require_replaceable(output, mode)

    digest = sha256_file(source)
    if digest != SOURCE_SHA256:
        raise ValueError(f"源文件摘要不匹配：期望 {SOURCE_SHA256}，实际 {digest}")

    tables = collect(source)
    for scheme_id, scheme in SCHEMES.items():
        stats = tables[scheme_id]
        if int(stats["records"]) != int(scheme["records"]):
            raise ValueError(
                f"方案 {scheme_id} 记录数不符：期望 {scheme['records']}，实际 {stats['records']}"
            )
        if int(stats["invalid_segments"]) != int(scheme["invalid_segments"]):
            raise ValueError(
                f"方案 {scheme_id} 无效段数不符：期望 {scheme['invalid_segments']}，"
                f"实际 {stats['invalid_segments']}"
            )
        if str(stats["sha256"]) != str(scheme["sha256"]):
            raise ValueError(
                f"方案 {scheme_id} 表摘要不符：期望 {scheme['sha256']}，实际 {stats['sha256']}"
            )

    if mode == "release":
        selected = releasable_schemes()
    else:
        selected = list(SCHEMES)

    output.parent.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=".auxiliary-staging-", dir=output.parent))
    try:
        for scheme_id in selected:
            scheme = SCHEMES[scheme_id]
            stats = tables[scheme_id]
            metadata = _metadata(scheme_id, scheme, stats, mode)
            if mode == "release":
                table_path = staging / f"{scheme_id}.tsv"
                metadata_path = staging / f"{scheme_id}-metadata.json"
                table_path.write_text(str(stats["text"]), encoding="utf-8")
                metadata_path.write_text(
                    json.dumps(metadata, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                    encoding="utf-8",
                )
                (staging / f"NOTICE-{scheme_id}.txt").write_text(
                    _notice(scheme_id, scheme, stats), encoding="utf-8"
                )
            else:
                table_path = staging / f"local-{scheme_id}" / "table.tsv"
                metadata_path = staging / f"local-{scheme_id}" / "manifest.json"
                table_path.parent.mkdir(parents=True, exist_ok=True)
                table_path.write_text(str(stats["text"]), encoding="utf-8")
                metadata_path.write_text(
                    json.dumps(metadata, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                    encoding="utf-8",
                )
            verify_manifest.validate(metadata_path, table_path)

        _require_replaceable(output, mode)
        if output.exists():
            shutil.rmtree(output)
        os.rename(staging, output)
    except Exception:
        shutil.rmtree(staging, ignore_errors=True)
        raise

    report: Dict[str, object] = {
        "mode": mode,
        "source": str(source),
        "source_sha256": SOURCE_SHA256,
        "output": str(output),
        "tables": {},
    }
    for scheme_id in selected:
        scheme = SCHEMES[scheme_id]
        stats = tables[scheme_id]
        report["tables"][scheme_id] = {
            "id": scheme_id if mode == "release" else f"local-{scheme_id}",
            "display_name": str(scheme["display_name"]),
            "status": str(scheme["status"]),
            "records": int(stats["records"]),
            "invalid_segments": int(stats["invalid_segments"]),
            "sha256": str(stats["sha256"]),
        }
    return report


def main(argv: List[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="从固定版本的万象源表生成辅助码表")
    parser.add_argument("--source", required=True, type=Path, help="aux_code.csv 路径")
    parser.add_argument("--output", required=True, type=Path, help="输出目录")
    parser.add_argument("--mode", required=True, choices=MODES, help="release 只输出已授权方案，local 输出全部方案")
    args = parser.parse_args(argv)

    try:
        report = build(args.source, args.output, args.mode)
    except (ValueError, OSError) as error:
        parser.exit(2, f"auxiliary-wanxiang: {error}\n")
    print(json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
