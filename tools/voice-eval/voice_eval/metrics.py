"""Scoring primitives shared by every platform's results.

Token rule (one place, used for every recognizer):
- each CJK character is one token;
- each run of ASCII letters/digits that contains a letter is one lowercase word (`github`, `v2`);
- a pure digit run is one token per digit, so numbers weigh the same as Chinese numerals;
- `%` and a `.` between digits are kept as tokens; all other punctuation and whitespace drop.

For Chinese this is CER; with English words it is the usual mixed error rate (MER). Reports call
both CER.
"""

from __future__ import annotations

import math
import re
import unicodedata

_WORD = re.compile(r"[a-z0-9]*[a-z][a-z0-9]*|\d|(?<=\d)\.(?=\d)|%")


def _cjk(ch: str) -> bool:
    code = ord(ch)
    return (
        0x3400 <= code <= 0x4DBF
        or 0x4E00 <= code <= 0x9FFF
        or 0xF900 <= code <= 0xFAFF
        or 0x20000 <= code <= 0x2FA1F
    )


def _halfwidth(text: str) -> str:
    return unicodedata.normalize("NFKC", text)


def tokens(text: str) -> list[str]:
    text = _halfwidth(text).lower()
    out: list[str] = []
    ascii_run: list[str] = []

    def flush() -> None:
        if ascii_run:
            out.extend(_WORD.findall("".join(ascii_run)))
            ascii_run.clear()

    for ch in text:
        if _cjk(ch):
            flush()
            out.append(ch)
        elif ch.isascii() and (ch.isalnum() or ch in ".%"):
            ascii_run.append(ch)
        else:
            flush()
    flush()
    return out


_DIGIT = {"零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
          "五": 5, "六": 6, "七": 7, "八": 8, "九": 9}
_UNIT = {"十": 10, "百": 100, "千": 1000}
_BIG = {"万": 10_000, "亿": 100_000_000}
_NUMERAL = "零〇一二两三四五六七八九十百千万亿"
_RUN = re.compile(f"[{_NUMERAL}]+(?:点[零〇一二三四五六七八九]+(?![十百千万亿]))?")


def _positional(run: str) -> int | None:
    """Value of a positional numeral like 三千五百 / 一百零八 / 两万; None if malformed."""
    total = section = digit = 0
    seen_digit = False
    for ch in run:
        if ch in _DIGIT:
            digit = _DIGIT[ch]
            seen_digit = True
        elif ch in _UNIT:
            section += (digit if seen_digit else 1) * _UNIT[ch]
            digit, seen_digit = 0, False
        elif ch in _BIG:
            section += digit
            total += section * _BIG[ch]
            section = digit = 0
            seen_digit = False
        else:
            return None
    return total + section + digit


def _convert(run: str) -> str:
    integer, _, fraction = run.partition("点")
    if any(ch in _UNIT or ch in _BIG for ch in integer):
        value = _positional(integer)
        if value is None:
            return run
        head = str(value)
    elif len(integer) >= 2 or fraction:
        # Digit-by-digit reading such as 二零二六 or 三点五.
        head = "".join(str(_DIGIT[ch]) for ch in integer)
    else:
        head = str(_DIGIT[integer])
    if fraction:
        head += "." + "".join(str(_DIGIT[ch]) for ch in fraction)
    return head


def normalize_numbers(text: str) -> str:
    """Canonical Arabic form for Chinese numerals, full-width digits and grouped thousands.

    Applied identically to reference and hypothesis, so a recognizer writing 2026 or 二零二六
    scores the same. Single numerals inside words (一下, 一起) also become digits on both sides;
    that is consistent, not idiomatic, and only the normalized CER uses it.
    """
    text = _halfwidth(text)
    text = re.sub(r"(?<=\d)[,，](?=\d{3}(?!\d))", "", text)

    def replace(match: re.Match[str]) -> str:
        run = match.group(0)
        if run.endswith("点"):
            return _convert(run[:-1]) + "点"
        return _convert(run)

    text = re.sub(r"百分之(" + _RUN.pattern + ")", lambda m: _convert(m.group(1)) + "%", text)
    return _RUN.sub(replace, text)


def edit_distance(ref: list[str], hyp: list[str]) -> int:
    previous = list(range(len(hyp) + 1))
    for i, r in enumerate(ref, 1):
        current = [i] + [0] * len(hyp)
        for j, h in enumerate(hyp, 1):
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (r != h))
        previous = current
    return previous[-1]


def cer(reference: str, hypothesis: str, normalize: bool = False) -> tuple[int, int]:
    """(edit errors, reference token count)."""
    if normalize:
        reference, hypothesis = normalize_numbers(reference), normalize_numbers(hypothesis)
    ref = tokens(reference)
    return edit_distance(ref, tokens(hypothesis)), len(ref)


def percentile(values: list[float], p: float) -> float | None:
    """Nearest-rank percentile; None for no data."""
    if not values:
        return None
    ordered = sorted(values)
    rank = max(1, math.ceil(p / 100 * len(ordered)))
    return ordered[rank - 1]
