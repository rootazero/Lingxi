"""把版本化清单子集接到 Rust 报告；输出只含已核对指标。"""
from .json_io import load_json
from .rows import read_rows, annotations, subset_rows
from .summary import summarize


def dataset_summary(dataset, report, *, variant="typed"):
    rows = read_rows(dataset.path)
    readings = annotations(dataset,rows)
    scheme = report["scheme"]
    expected = [(r["data_row"], r["sentence"], readings[r["data_row"]]["canonical_"+scheme]
                 if variant == "canonical" else r[scheme]) for r in rows]
    for source in report["passes"]:
        actual = [(r["data_row"], r["reference"], r["typed_keys"]) for r in source["cases"]]
        if actual != expected:
            raise ValueError("summary report case identity mismatch")
    groups = subset_rows(dataset,rows,readings)
    changed = None
    if dataset.input_kind == "typed" and variant == "typed" and readings:
        scheme = report["scheme"]
        changed = [r["data_row"] for r in rows if r[scheme]!=readings[r["data_row"]]["canonical_"+scheme]]
    if dataset.generation_record and variant == "typed":
        record = load_json(dataset.generation_record)
        scheme = report["scheme"]
        changed = [i+1 for i,r in enumerate(r for r in record["rows"] if not r["dropped"])
                   if r["typed_"+scheme]!=r["canonical_"+scheme]]
    summary = summarize(report,[dict(id=name,data_rows=ids) for name,ids in groups.items()],changed_rows=changed)
    result = []
    for source in summary:
        for name,counts in {"all":source["totals"],**source["subsets"]}.items():
            result.append(dict(dataset=dataset.id,scheme=report["scheme"],**{"pass":source["kind"],"subset":name},**counts))
    return summary,result
