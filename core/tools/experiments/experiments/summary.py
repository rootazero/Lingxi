"""核对逐句分子分母，按数据行汇总；空桶的率为 null。"""
import csv
import math
from .json_io import version, write_json


def _integer(value):
    if type(value) is not int or value < 0:
        raise ValueError("invalid integer count")
    return value


def _cases(cases):
    if not isinstance(cases, list):
        raise ValueError("cases must be a list")
    seen = set()
    for case in cases:
        index = _integer(case["data_row"])
        if index == 0 or index in seen:
            raise ValueError("duplicate or invalid data_row")
        seen.add(index)
        reference = case["reference"]
        if not isinstance(reference,str) or case["ref_chars"] != len(reference):
            raise ValueError("reference character count mismatch")
        if case["status"] == "evaluated":
            hypothesis = case["hypothesis"]
            if not isinstance(hypothesis,str) or type(case["exact"]) is not bool:
                raise ValueError("invalid evaluated hypothesis/exact")
            matched = sum(a==b for a,b in zip(reference,hypothesis))
            if _integer(case["matched"]) != matched or case["exact"] != (reference==hypothesis):
                raise ValueError("case metrics differ from positional comparison")
        elif case["status"] == "skipped":
            if case["reason"] != "max_keys" or any(case[n] is not None for n in ("hypothesis","matched","exact")):
                raise ValueError("invalid skipped case")
        else:
            raise ValueError("unknown case status")
    return seen


def totals(cases):
    evaluated = [c for c in cases if c["status"]=="evaluated"]
    skipped = [c for c in cases if c["status"]=="skipped"]
    matched, denominator = sum(c["matched"] for c in evaluated), sum(c["ref_chars"] for c in evaluated)
    exact = sum(c["exact"] for c in evaluated)
    return dict(evaluated=len(evaluated),skipped=len(skipped),exact=exact,matched=matched,ref_chars=denominator,
                keys=sum(len(c["typed_keys"].encode("utf-8")) for c in evaluated),
                skipped_ref_chars=sum(c["ref_chars"] for c in skipped),
                char_accuracy=matched/denominator if denominator else None,
                sentence_accuracy=exact/len(evaluated) if evaluated else None,
                empty_reason="zero_evaluated_samples" if not evaluated else None)


def _crosscheck(expected, actual):
    for name in ("evaluated","skipped","exact","matched","ref_chars","keys"):
        if _integer(expected[name]) != actual[name]:
            raise ValueError(f"totals mismatch: {name}")
    for name in ("char_accuracy","sentence_accuracy"):
        value = expected[name]
        if actual[name] is None:
            if value is not None:
                raise ValueError(f"totals empty rate mismatch: {name}")
        elif isinstance(value,bool) or not isinstance(value,(int,float)) or not math.isclose(value,actual[name],abs_tol=1e-12):
            raise ValueError(f"totals ratio mismatch: {name}")


def summarize(report, subsets, *, changed_rows=None):
    version(report)
    if report.get("scheme") not in ("quanpin","xiaohe") or not isinstance(report.get("passes"),list) or not report["passes"]:
        raise ValueError("report scheme/passes missing")
    result, kinds, first_ids = [], set(), None
    for source in report["passes"]:
        if source["kind"] not in ("cold","learned","eval") or source["kind"] in kinds:
            raise ValueError("unknown/duplicate pass kind")
        kinds.add(source["kind"])
        cases = source["cases"]
        ids = _cases(cases)
        if first_ids is not None and ids != first_ids:
            raise ValueError("pass case coverage mismatch")
        first_ids = ids
        actual = totals(cases)
        _crosscheck(source["totals"],actual)
        grouped = {}
        for subset in subsets:
            if subset["id"] in grouped or "data_rows" not in subset:
                raise ValueError("duplicate/unresolved subset")
            wanted = subset["data_rows"]
            if len(set(wanted)) != len(wanted) or not set(wanted).issubset(ids):
                raise ValueError("subset data_rows missing/duplicate")
            grouped[subset["id"]] = totals([c for c in cases if c["data_row"] in set(wanted)])
        for name,lo,hi in (("long-11-15",11,15),("long-16-20",16,20)):
            long_bucket = totals([c for c in cases if lo <= c["ref_chars"] <= hi])
            if name in grouped and grouped[name] != long_bucket:
                raise ValueError("declared long subset differs from character bucket")
            grouped[name] = long_bucket
        if changed_rows is not None:
            if len(set(changed_rows)) != len(changed_rows) or not set(changed_rows).issubset(ids):
                raise ValueError("changed data_rows missing/duplicate")
            grouped["changed"] = totals([c for c in cases if c["data_row"] in set(changed_rows)])
        result.append(dict(kind=source["kind"],totals=actual,subsets=grouped))
    return result


def write_summary(directory, rows):
    directory.mkdir(parents=True,exist_ok=True)
    write_json(directory/"summary.json",rows)
    columns = ["dataset","scheme","pass","subset","evaluated","skipped","matched","ref_chars","exact","char_accuracy","sentence_accuracy"]
    with (directory/"summary.csv").open("w",encoding="utf-8",newline="") as file:
        writer = csv.DictWriter(file,fieldnames=columns)
        writer.writeheader()
        for row in rows:
            writer.writerow({name: row.get(name) for name in columns})
    lines = ["# 实验汇总","", "空桶准确率为空；字准确率为按位置匹配数/参考字数。", "",
             "|集合|方案|遍次|子集|有效/跳过|匹配/字数|整句|字准确率|", "|---|---|---|---|---|---|---|---|"]
    for row in rows:
        accuracy = "空" if row["char_accuracy"] is None else f'{row["char_accuracy"]:.4%}'
        label = str(row["dataset"]).replace("|","\\|").replace("\n"," ")
        lines.append(f'|{label}|{row["scheme"]}|{row["pass"]}|{row["subset"]}|{row["evaluated"]}/{row["skipped"]}|{row["matched"]}/{row["ref_chars"]}|{row["exact"]}|{accuracy}|')
    (directory/"summary.md").write_text("\n".join(lines)+"\n",encoding="utf-8")
