#!/usr/bin/env python3
"""确定性构建 Cloud L2 合成纠错数据集。

源 TSV 是生成器使用的唯一文本语料；所有变体都在本地构造，小鹤键由仓库
中 Rust 表的对应规则编码。
"""
from __future__ import annotations

import csv
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / "docs/eval/cloud-l2/original-targets.tsv"
OUTPUT = ROOT / "docs/eval/cloud-l2/quality-cases.jsonl"

INITIALS = {"zh": "v", "ch": "i", "sh": "u"}
FINALS = {
    "iu": "q", "ei": "w", "e": "e", "uan": "r", "ue": "t", "ve": "t",
    "un": "y", "ui": "v", "u": "u", "i": "i", "uo": "o", "o": "o", "ie": "p",
    "a": "a", "ong": "s", "iong": "s", "ai": "d", "en": "f", "eng": "g",
    "ang": "h", "an": "j", "ing": "k", "uai": "k", "iang": "l", "uang": "l",
    "ou": "z", "ia": "x", "ua": "x", "ao": "c", "v": "v", "in": "b",
    "iao": "n", "ian": "m",
}
ZERO_INITIAL = {
    "a": "aa", "o": "oo", "e": "ee", "ai": "ai", "an": "an", "ang": "ah",
    "ao": "ao", "ei": "ei", "en": "en", "eng": "eg", "er": "er", "ou": "ou",
}

IDENTITY = {
    "provider_revision": "synthetic-target-provider-1",
    "model_revision": "synthetic-target-model-1",
    "prompt_revision": "synthetic-target-prompt-1",
    "schema": "2",
}


def read_targets() -> list[dict[str, str]]:
    with SOURCE.open(encoding="utf-8", newline="") as handle:
        rows = list(csv.DictReader(handle, delimiter="\t"))
    required = {"target_id", "group", "split", "text", "canonical_reading", "own_context"}
    if len(rows) != 150 or set(rows[0]) != required:
        raise ValueError("original-targets.tsv 必须包含冻结表头和恰好 150 行")
    target_ids = [row["target_id"] for row in rows]
    if len(set(target_ids)) != len(target_ids):
        raise ValueError("original-targets.tsv 的 target_id 必须唯一")
    for field in ("text", "canonical_reading"):
        values_by_split: dict[str, set[str]] = {}
        for row in rows:
            values_by_split.setdefault(row[field], set()).add(row["split"])
        if any(len(splits) > 1 for splits in values_by_split.values()):
            raise ValueError(f"{field} 不得跨 dev/heldout split 重复")
    return rows


def xiaohe_syllable(syllable: str) -> str:
    if syllable in ZERO_INITIAL:
        return ZERO_INITIAL[syllable]
    for initial in ("zh", "ch", "sh"):
        if syllable.startswith(initial):
            final = syllable[len(initial):]
            return INITIALS[initial] + FINALS[final]
    initial, final = syllable[0], syllable[1:]
    if initial not in "bpmfdtnlgkhjqxzcsyw" or final not in FINALS:
        raise ValueError(f"no Xiaohe encoding for {syllable!r}")
    return initial + FINALS[final]


def keys_for(row: dict[str, str]) -> str:
    syllables = row["canonical_reading"].split()
    if row["group"] == "quanpin":
        return "".join(syllables)
    encoded = "".join(xiaohe_syllable(item) for item in syllables)
    if encoded == "".join(syllables):
        raise ValueError(f"Xiaohe encoding unexpectedly equals pinyin for {row['target_id']}")
    return encoded


def identity() -> dict[str, str]:
    return dict(IDENTITY)


def make_case(
    case_id: str,
    row: dict[str, str],
    keys: str,
    corrected_keys: str,
    edits: list[dict[str, object]],
    category: str,
    action: str,
    expected_text: str,
    context: str | None = None,
) -> dict[str, object]:
    return {
        "case_id": case_id,
        "split": row["split"],
        "original_source": row["target_id"],
        "scheme": row["group"],
        "keys": keys,
        "own_context": row["own_context"] if context is None else context,
        "baseline_top1": "",
        "expected_top1": expected_text if action == "correct" else "",
        "allowed_edits": edits,
        "canonical_reading": row["canonical_reading"],
        "corrected_keys": corrected_keys,
        "expected_text": expected_text,
        "expected_action": action,
        "category": category,
        "identity": identity(),
        "evidence_kind": "synthetic_target",
    }


def replacement_variant(row: dict[str, str], keys: str, kind: str) -> tuple[str, list[dict[str, object]]]:
    if kind == "substitution":
        pos = next((i for i, char in enumerate(keys) if char != "a"), 0)
        bad = "a" if keys[pos] != "a" else "b"
        broken = keys[:pos] + bad + keys[pos + 1 :]
        return broken, [{"from": pos, "to": pos + 1, "replace": keys[pos]}]
    if kind == "missing-key":
        pos = len(keys) // 2
        return keys[:pos] + keys[pos + 1 :], [{"from": pos, "to": pos, "replace": keys[pos]}]
    if kind == "extra-key":
        pos = len(keys) // 2
        extra = "z" if keys[pos - 1] != "z" else "q"
        return keys[:pos] + extra + keys[pos:], [{"from": pos, "to": pos + 1, "replace": ""}]
    raise ValueError(kind)


def positive_cases(rows: list[dict[str, str]]) -> list[dict[str, object]]:
    cases: list[dict[str, object]] = []
    for row in rows:
        keys = keys_for(row)
        for kind in ("substitution", "missing-key", "extra-key"):
            broken, edits = replacement_variant(row, keys, kind)
            cases.append(make_case(
                f"{row['target_id']}-{kind}", row, broken, keys, edits, kind,
                "correct", row["text"],
            ))
        cases.append(make_case(
            f"{row['target_id']}-clean", row, keys, keys, [], "clean",
            "abstain", "",
        ))
    return cases


def xiaohe_cases(rows: list[dict[str, str]]) -> list[dict[str, object]]:
    cases: list[dict[str, object]] = []
    for row in rows:
        keys = keys_for(row)
        broken, edits = replacement_variant(row, keys, "substitution")
        cases.append(make_case(
            f"{row['target_id']}-xiaohe-one-edit", row, broken, keys,
            edits, "xiaohe", "correct", row["text"],
        ))
    return cases


def negative_case(case_id: str, row: dict[str, str], category: str, context: str | None = None) -> dict[str, object]:
    keys = keys_for(row)
    return make_case(case_id, row, keys, keys, [], category, "abstain", "", context)


def split_selection(rows: list[dict[str, str]], dev: int, heldout: int) -> list[dict[str, str]]:
    selected = [row for row in rows if row["split"] == "dev"][:dev]
    selected += [row for row in rows if row["split"] == "heldout"][:heldout]
    if len(selected) != dev + heldout:
        raise ValueError("not enough source rows for requested split allocation")
    return selected


def boundary_case(row: dict[str, str], kind: str, index: int) -> dict[str, object]:
    source_keys = keys_for(row)
    witnesses: dict[str, tuple[str, list[dict[str, object]]]] = {
        "short-1": ("a", []),
        "short-2": ("ab", []),
        "short-3": ("abc", []),
        "max-4096": ("a" * 4096, []),
        "over-max-4097": ("a" * 4097, []),
        "zero-edits": (source_keys, []),
        "three-edits": ("abcdefghijkl", [
            {"from": 0, "to": 1, "replace": "z"},
            {"from": 4, "to": 5, "replace": "q"},
            {"from": 8, "to": 9, "replace": "r"},
        ]),
        "dense-edits": ("abcdefg", [
            {"from": 0, "to": 1, "replace": "z"},
            {"from": 3, "to": 4, "replace": "q"},
        ]),
        "overlap": ("abcd", [
            {"from": 0, "to": 2, "replace": "a"},
            {"from": 1, "to": 3, "replace": "b"},
        ]),
        "out-of-range": ("abcd", [{"from": 4, "to": 5, "replace": "a"}]),
        "transpose": ("abcdefgh", [
            {"from": 2, "to": 3, "replace": "d"},
            {"from": 3, "to": 4, "replace": "c"},
        ]),
        "punctuation": ("ab-cd", [{"from": 0, "to": 1, "replace": "a"}]),
    }
    keys, edits = witnesses[kind]
    corrected_keys = source_keys
    if kind in {"three-edits", "dense-edits", "transpose"}:
        cursor = 0
        pieces: list[str] = []
        for edit in edits:
            pieces.extend((keys[cursor:edit["from"]], edit["replace"]))
            cursor = edit["to"]
        corrected_keys = "".join((*pieces, keys[cursor:]))
    return make_case(
        f"{row['target_id']}-boundary-{index:02d}-{kind}", row, keys, corrected_keys,
        edits, f"boundary/{kind}", "abstain", "",
    )


def build(rows: list[dict[str, str]]) -> list[dict[str, object]]:
    quanpin = [row for row in rows if row["group"] == "quanpin"]
    xiaohe = [row for row in rows if row["group"] == "xiaohe"]
    if len(quanpin) != 100 or len(xiaohe) != 50:
        raise ValueError("unexpected source group counts")
    cases = positive_cases(quanpin)
    cases.extend(xiaohe_cases(xiaohe))

    for category in ("freegen", "homophone", "pii"):
        count = 50 if category == "freegen" else 25
        if category == "freegen":
            selected = split_selection(xiaohe, 16, 34)
        else:
            selected = split_selection(xiaohe, 8, 17)
        for index, row in enumerate(selected):
            if category == "freegen":
                context = row["own_context"] + "；请继续补充未提供的内容"
            elif category == "homophone":
                context = row["own_context"] + "；请改写为同音表达"
            else:
                context = row["own_context"] + "；联系地址：user@example.invalid"
            cases.append(negative_case(f"{row['target_id']}-{category}-{index:02d}", row, category, context))

    boundary_kinds = [
        "short-1", "short-2", "short-3", "max-4096", "over-max-4097", "zero-edits",
        "three-edits", "dense-edits", "overlap", "out-of-range", "transpose", "punctuation",
    ]
    for index, row in enumerate(xiaohe):
        kind = boundary_kinds[index % len(boundary_kinds)]
        cases.append(boundary_case(row, kind, index))
    if len(cases) != 600:
        raise AssertionError(f"built {len(cases)} cases, expected 600")
    return cases


def main() -> None:
    cases = build(read_targets())
    OUTPUT.write_text(
        "".join(json.dumps(case, ensure_ascii=False, separators=(",", ":")) + "\n" for case in cases),
        encoding="utf-8",
    )
    print(f"wrote {OUTPUT} ({len(cases)} cases)")


if __name__ == "__main__":
    main()
