"""Score runner JSONL against the manifest and render aggregate tables (no transcripts).

Runner contract, one JSON object per line:
    {"key": "spk1/daily-001", "text": str, "audio_ms": int, "compute_ms": int,
     "first_partial_ms": int|null, "final_after_stop_ms": int|null, "error": str|null}
and a last line:
    {"summary": true, "recognizer": str, "pace": "fast"|"realtime", "load_ms": int,
     "idle_rss_kb": int, "peak_rss_kb": int, ...}

Accuracy comes from the `fast` run of a recognizer (the `realtime` run if there is no fast one).
Latency comes only from `realtime` runs. Missing and failed items count as empty output.
Sentence accuracy uses the number-normalized comparison.
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path

from . import corpus, manifest, metrics


@dataclass
class Run:
    summary: dict
    rows: dict[str, dict]


def read_run(path: Path) -> Run:
    summary, rows = None, {}
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        record = json.loads(line)
        if record.get("summary"):
            summary = record
        else:
            rows[record["key"]] = record
    if summary is None:
        raise ValueError(f"{path}: no summary line (runner did not finish)")
    return Run(summary, rows)


def _compact(text: str) -> str:
    return "".join(metrics.normalize_numbers(text).lower().split())


def _quantiles(values: list[float]) -> tuple | None:
    if not values:
        return None
    return tuple(metrics.percentile(values, p) for p in (50, 95, 99))


def _accuracy(manifest_data: dict, items: dict[str, corpus.Item], run: Run) -> dict:
    out = {"errors": 0, "norm_errors": 0, "ref_tokens": 0, "norm_ref_tokens": 0}
    by_category: dict[str, list[int]] = {}
    norm_by_category: dict[str, list[int]] = {}
    ok = correct = numbers = number_misses = entities = entity_misses = 0
    speakers = set()
    for entry in manifest_data["items"]:
        key = f"{entry['speaker']}/{entry['id']}"
        item = items[entry["id"]]
        speakers.add(entry["speaker"])
        row = run.rows.get(key)
        failed = row is None or row.get("error")
        text = "" if failed else (row.get("text") or "")
        ok += not failed
        errors, total = metrics.cer(item.text, text)
        norm_errors, norm_total = metrics.cer(item.text, text, normalize=True)
        out["errors"] += errors
        out["ref_tokens"] += total
        out["norm_errors"] += norm_errors
        out["norm_ref_tokens"] += norm_total
        for table, e, t in ((by_category, errors, total), (norm_by_category, norm_errors, norm_total)):
            cell = table.setdefault(item.category, [0, 0])
            cell[0] += e
            cell[1] += t
        correct += norm_errors == 0
        hypothesis = _compact(text)
        numbers += len(item.numbers)
        number_misses += sum(n not in hypothesis for n in item.numbers)
        entities += len(item.entities)
        entity_misses += sum(_compact(e) not in hypothesis for e in item.entities)
    count = len(manifest_data["items"])
    out.update(
        coverage=(ok, count),
        sentence_correct=(correct, count),
        number_errors=(number_misses, numbers),
        entity_errors=(entity_misses, entities),
        by_category={k: tuple(v) for k, v in by_category.items()},
        norm_by_category={k: tuple(v) for k, v in norm_by_category.items()},
        speakers=len(speakers),
    )
    rtf = [r["compute_ms"] / r["audio_ms"] for r in run.rows.values()
           if not r.get("error") and r.get("audio_ms")]
    out["rtf"] = _quantiles(rtf)
    return out


def score(manifest_data: dict, items: list[corpus.Item], runs: list[Run]) -> dict:
    by_id = {item.id: item for item in items}
    grouped: dict[str, dict[str, Run]] = {}
    for run in runs:
        grouped.setdefault(run.summary["recognizer"], {})[run.summary.get("pace", "fast")] = run
    results = {}
    for name, paces in grouped.items():
        accuracy_run = paces.get("fast") or paces["realtime"]
        result = _accuracy(manifest_data, by_id, accuracy_run)
        realtime = paces.get("realtime")
        for field in ("first_partial_ms", "final_after_stop_ms"):
            values = [] if realtime is None else [
                r[field] for r in realtime.rows.values()
                if not r.get("error") and r.get(field) is not None
            ]
            result[field] = _quantiles(values)
        summaries = [run.summary for run in paces.values()]
        result["idle_rss_kb"] = max((s.get("idle_rss_kb") or 0 for s in summaries), default=0)
        result["peak_rss_kb"] = max((s.get("peak_rss_kb") or 0 for s in summaries), default=0)
        result["load_ms"] = max((s.get("load_ms") or 0 for s in summaries), default=0)
        results[name] = result
    return results


def _pct(pair: tuple[int, int]) -> str:
    errors, total = pair
    return "—" if not total else f"{100 * errors / total:.1f}%"


def _q(values: tuple | None, digits: int = 0) -> str:
    if values is None:
        return "未测"
    return " / ".join(f"{v:.{digits}f}" for v in values)


def markdown(results: dict) -> str:
    names = list(results)
    categories = list(corpus.QUOTA)
    lines = ["## 总体", "",
             "| 识别器 | 覆盖 | 说话人 | CER | CER（数字归一化） | 整句全对 | 数字错误 | 专名/术语错误 |"
             " RTF P50/P95 | 首字 P50/P95/P99 ms | 停止→最终 P50/P95/P99 ms | 加载 ms | 空闲/峰值内存 MB |",
             "| --- |" + " --- |" * 12]
    for name in names:
        r = results[name]
        ok, count = r["coverage"]
        correct, _ = r["sentence_correct"]
        lines.append(
            f"| {name} | {ok}/{count} | {r['speakers']} | {_pct((r['errors'], r['ref_tokens']))} | "
            f"{_pct((r['norm_errors'], r['norm_ref_tokens']))} | "
            f"{100 * correct / count if count else 0:.1f}% | {_pct(r['number_errors'])} | "
            f"{_pct(r['entity_errors'])} | {_q(r['rtf'][:2] if r['rtf'] else None, 3)} | "
            f"{_q(r['first_partial_ms'])} | {_q(r['final_after_stop_ms'])} | {r['load_ms']} | "
            f"{r['idle_rss_kb'] / 1024:.0f} / {r['peak_rss_kb'] / 1024:.0f} |"
        )
    lines += ["", "## 分场景 CER（数字归一化）", "",
              "| 识别器 | " + " | ".join(categories) + " |",
              "| --- |" + " --- |" * len(categories)]
    for name in names:
        cells = [_pct(results[name]["norm_by_category"].get(c, (0, 0))) for c in categories]
        lines.append(f"| {name} | " + " | ".join(cells) + " |")
    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python3 -m voice_eval.report")
    parser.add_argument("--results", nargs="+", type=Path, required=True)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    data = manifest.load(manifest.eval_dir())
    text = markdown(score(data, corpus.load(), [read_run(p) for p in args.results]))
    if args.out:
        args.out.write_text(text, encoding="utf-8")
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
