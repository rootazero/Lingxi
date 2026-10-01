"""D 最终 v3 与原始尝试分开索引。"""
from pathlib import Path
import shlex
from .evidence_extract import extract_run, reference, auxiliary_group, public_value, symbols_for
from .json_io import load_json
from .summary import summarize
from .evidence_selection import selected_runs, apply_selection


MEASUREMENTS = {f"{name}-{scheme}-v3" for name in
                ("hand-cold", "hand-learn", "long-48", "long-96")
                for scheme in ("quanpin", "xiaohe")}
GENERATIONS = {f"{name}-v3-{repeat}" for name in
               ("neighbor-q", "neighbor-x", "fuzzy") for repeat in (1, 2)}
MATRICES = [(f"experiments/fixture-v3/{kind}-matrix", kind + "_subruns", "matrix.json")
            for kind in ("spelling", "learning")]


def counts_d(groups):
    final = [g for g in groups if g.get("final")]
    ids = {g["group_id"] for g in final if g["status"] == "success"}
    summary_rows = {r["summary_row"] for g in final for r in g["report_refs"]
                    if isinstance(r, dict) and "summary_row" in r}
    return {"measurements": len(ids & {"experiments/" + n for n in MEASUREMENTS}),
            "generations": len(ids & {"experiments/" + n for n in GENERATIONS}),
            "spelling_subruns": sum(g.get("cohort") == "spelling_subruns" and
                                     g["status"] == "success" for g in final),
            "learning_subruns": sum(g.get("cohort") == "learning_subruns" and
                                     g["status"] == "success" for g in final),
            "gates": sum(n.startswith("evidence/gates/") for n in ids),
            "preparation_commands": sum("fixture-v3/prepare-" in g["group_id"] and
                any(c["public"].get("exit_code") == 0 for c in g["commands"]) for g in final),
            "summary_rows": len(summary_rows)}


def final_d(relative):
    head = Path(relative).parts[1] if len(Path(relative).parts) > 1 else ""
    return head in MEASUREMENTS | GENERATIONS | {"fixture-v3", "build-d-v3"}


def collect_d(archive: Path, repo: Path, mappings: dict[str, Path]) -> list[dict]:
    archive = Path(archive).resolve()
    roots = {"ARCHIVE": archive, "REPO": Path(repo).resolve()}
    for i, path in enumerate(sorted(set(Path(p).resolve() for p in mappings.values()))):
        if not any(path.is_relative_to(root) for root in roots.values()):
            roots[f"EXTERNAL_{i}"] = path
    directories = {p.parent for p in archive.rglob("provenance.json")}
    directories.update(p.parent.parent for p in archive.rglob("logs/command.json"))
    directories.update(p.parent for p in archive.rglob("command.json")
                       if p.parent.name != "logs")
    groups = []
    for directory in sorted(directories):
        group = extract_run(directory, roots, mappings)
        group["final"] = final_d(directory.relative_to(archive))
        if group["final"]:
            group["report_refs"] = ["docs/eval/2026-09-30-evaluation-reproducibility.md"]
        groups.append(group)
    apply_selection(groups, selected_runs(archive, roots, mappings, MATRICES), MATRICES, roots)
    for group in groups:
        if not group["final"] and group["status"] == "success":
            group["status"] = "superseded"
    ids = {g["group_id"] for g in groups}
    for group in groups:
        parent = Path(group["group_id"]).parent.as_posix()
        if parent in ids:
            group["parent_group_id"] = parent
    return groups


def attach_summary(groups, archive):
    path = Path(archive) / "experiments/measured-summary-v3/summary.json"
    if not path.exists():
        return
    by_id = {g["group_id"]: g for g in groups}
    fields = ("evaluated", "skipped", "matched", "ref_chars", "exact", "keys")
    for number, row in enumerate(load_json(path), 1):
        group_id = f"experiments/{row['experiment']}-{row['scheme']}-v3"
        group = by_id[group_id]
        report = load_json(Path(archive) / group_id / "report.json")
        subsets = [{"id": "polyphone-20", "data_rows": list(range(181, 201))}]
        summaries = summarize(report, subsets if row["dataset"] == "hand-200" and
                              len(report["passes"][0]["cases"]) == 200 else [])
        source = next(item for item in summaries if item["kind"] == row["pass"])
        actual = source["totals"] if row["subset"] == "all" else source["subsets"][row["subset"]]
        if any(row[field] != actual[field] for field in fields):
            raise ValueError(f"D summary row {number} mismatches source report")
        group["report_refs"].append({"summary": reference(path, {"ARCHIVE": archive}),
            "summary_row": number, "pass": row["pass"], "subset": row["subset"],
            **{field: actual[field] for field in fields}})


def attach_gates(groups, archive):
    path = Path(archive) / "evidence/final-review-gates.json"
    if not path.exists():
        return
    roots = {"ARCHIVE": Path(archive)}
    original = reference(path, roots)
    for record in load_json(path):
        gate = record["gate"]
        groups.append({"group_id": "evidence/gates/" + gate, "kind": "check",
            "status": "success" if record["exit_code"] == 0 else "failure",
            "final": True, "scheme": "not-applicable", "parent_group_id": None,
            "config": None, "build": None, "inputs": [],
            "commands": [{"original": original, "public": {"argv": record["argv"],
                "cwd": "${REPO}", "exit_code": record["exit_code"],
                "environment": "inherited; not independently recorded"},
                "representation": "argv from retained gates.json; cwd from driver script"}],
            "outputs": [reference(Path(archive) / f"evidence/final-review-{gate}.log", roots)],
            "report_refs": ["docs/eval/2026-09-30-evaluation-reproducibility.md"],
            "reproduction": {"policy": "run gate on fresh corresponding source checkout"},
            "not_applicable": {"parent_group_id": "independent check", "config": "gate argv",
                               "build": "engineering gate; no single measured release binary"}})


def attach_checks(groups, archive, repo, mappings):
    roots = {"ARCHIVE": Path(archive), "REPO": Path(repo)}
    for i, target in enumerate(sorted(set(Path(p).resolve() for p in mappings.values()))):
        if not any(target.is_relative_to(Path(root).resolve()) for root in roots.values()):
            roots[f"EXTERNAL_{i}"] = target
    symbols = symbols_for(mappings, roots)
    path = Path(archive) / "evidence/final-review-hand-keys.log"
    if path.exists():
        lines = [line for line in path.read_text().splitlines()
                 if line.startswith(("mkdir ", "data/", "python3 ", "cmp "))]
        commands = [{"original": reference(path, roots),
            "public": {"argv": public_value(shlex.split(line), symbols), "cwd": "${REPO}"},
            "representation": "command echoed by make into original log; exit not separately recorded"}
            for line in lines]
        outputs = [reference(p, roots) for p in
                   (Path(archive) / "experiments/make-v3/hand-key-check").glob('*') if p.is_file()]
        groups.append(auxiliary_group("evidence/hand-keys", commands, outputs + [reference(path, roots)],
                                      status="missing_evidence"))
    path = Path(archive) / "evidence/final-review-summarize.log"
    if path.exists():
        args = ["python3", "-m", "lingxi_experiments", "summarize", "--config",
                "${ARCHIVE}/experiments/hand-cold.json", "--dataset", "hand-200", "--run",
                "${ARCHIVE}/experiments/hand-cold-quanpin-v3", "--output",
                "${ARCHIVE}/experiments/cli-summary-v3"]
        command = {"original": reference(path, roots), "public": {"argv": args, "cwd": "${REPO}"},
                   "representation": "reconstructed replay from output and inputs; original argv not retained"}
        outputs = [reference(p, roots) for p in (Path(archive) / "experiments/cli-summary-v3").glob('*')
                   if p.is_file()]
        groups.append(auxiliary_group("evidence/cli-summary", [command], outputs,
                                      status="missing_evidence"))
