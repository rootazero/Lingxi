"""E 各来源版本、最终扫描和自定义 harness 的只读适配。"""
from pathlib import Path
from .evidence_extract import extract_run, reference, auxiliary_group, symbols_for, public_value
from .json_io import load_json
from .evidence_selection import selected_runs, apply_selection


FAMILIES = [(f"e-batch/scans-v2/{kind}", cohort, "matrix.json") for kind, cohort in
            (("spelling-matrix", "spelling_subruns"), ("learning-matrix", "learning_subruns"),
             ("interaction", "interaction_subruns"))]
FAMILIES += [("e-batch/quality", "quality_runs", "index.json"),
             ("e-batch/update-switches", "updates_runs", "index.json")]


def _roots(archive, repo, mappings):
    roots = {"ARCHIVE": Path(archive).resolve(), "REPO": Path(repo).resolve()}
    for i, target in enumerate(sorted(set(Path(p).resolve() for p in mappings.values()))):
        if not any(target.is_relative_to(root) for root in roots.values()):
            roots[f"EXTERNAL_{i}"] = target
    return roots


def _final(group_id):
    parts = Path(group_id).parts
    return len(parts) > 1 and parts[0] == "e-batch" and parts[1] in {
        "scans-v2", "quality", "update-switches", "inputs", "build-inputs", "build-scan-v2",
        "build-final", "performance", "errors", "compatibility", "gates"} and \
        "initial-classification" not in parts


def _frozen(groups, archive):
    path = archive / "e-batch/scans-v2/frozen-config.json"
    if not path.is_file():
        return
    data = load_json(path)
    outputs = [reference(path, {"ARCHIVE": archive})]
    outputs += [reference(path.parent / rel, {"ARCHIVE": archive}, expected)
                for rel, expected in data.get("evidence", {}).items()]
    group = auxiliary_group("e-batch/scans-v2/frozen", [], outputs, kind="selection")
    group["source_commit"] = data["source_commit"]
    group["selected_cross_passes"] = data["selected_cross_passes"]
    group["reason"] = data.get("reason")
    groups.append(group)


def _registries(groups, archive, roots, mappings):
    symbols = symbols_for(mappings, roots)
    for family in ("performance", "gates"):
        path = archive / "e-batch" / family / "commands.json"
        if not path.is_file():
            continue
        records = [(record, "initial") for record in load_json(path)]
        accepted = path.parent / "accepted.json"
        if accepted.is_file():
            records += [(record, "accepted") for record in load_json(accepted)["checks"]]
        for record, phase in records:
            name = record["name"]
            command = {"original": reference(path if phase == "initial" else accepted, roots),
                "public": public_value({"argv": record["argv"], "cwd": "${REPO}",
                    "environment": record.get("environment", "not separately recorded"),
                    "exit_code": record["exit_code"]}, symbols), "representation": "retained command registry"}
            log = archive / record["log"] if record.get("log", "").startswith("e-batch/") else None
            if record.get("log", "").startswith("data/e-batch/"):
                log = archive / record["log"][5:]
            log = log or path.parent / (name + ".log")
            expected = record.get("log_sha256", record.get("sha256"))
            outputs = [reference(log, roots, expected)] if log.is_file() else []
            group = auxiliary_group(f"e-batch/{family}/commands/{phase}/{name}", [command], outputs,
                kind="performance" if family == "performance" else "check",
                status="success" if record["exit_code"] == 0 else "failure")
            group["final"] = family == "performance" or phase == "accepted"
            if family == "gates" and phase == "initial" and group["status"] == "success":
                group["status"] = "superseded"
            groups.append(group)


def _errors(groups, archive):
    for name in ("current-140", "original-140-retested"):
        path = archive / "e-batch/errors" / (name + ".json")
        if path.is_file():
            data = load_json(path)
            group = auxiliary_group("e-batch/errors/" + name, [],
                [reference(path, {"ARCHIVE": archive})], kind="error-analysis")
            group["cases"] = len(data["rows"])
            group["fixed"] = data.get("fixed")
            group["remaining"] = data.get("remaining")
            group["source_commit"] = "e944b2d1206f88fdba4fbfd994ee92fd178a5997"
            groups.append(group)


def _scripts(groups, archive):
    for path in sorted((archive / "e-batch").glob('*.py')):
        group = auxiliary_group("e-batch/scripts/" + path.name, [],
            [reference(path, {"ARCHIVE": archive})], kind="source", status="missing_evidence")
        group["reproduction"]["policy"] = "retained driver source; original shell argv not always recorded"
        group["commands"] = [{"original": reference(path, {"ARCHIVE": archive}),
            "public": {"argv": ["python3", "${ARCHIVE}/e-batch/" + path.name],
                       "cwd": "${REPO}", "environment": {"PYTHONPATH": "tools/experiments"}},
            "representation": "reconstructed driver invocation from source; original shell argv absent"}]
        groups.append(group)


def _archive_group(groups, archive):
    path = archive / "archive-manifest.json"
    if not path.is_file():
        return
    roots = {"ARCHIVE": archive}
    data = load_json(path)
    outputs = [reference(archive / rel, roots, expected)
               for rel, expected in data["artifacts"].items()]
    outputs.append(reference(path, roots))
    binary_map = archive / "binary-map.json"
    if binary_map.is_file():
        outputs.append(reference(binary_map, roots))
        for item in load_json(binary_map):
            descriptor = reference(Path(item["archived"]), roots, item["sha256"])
            descriptor["artifact_kind"] = "executable"
            outputs.append(descriptor)
    group = auxiliary_group("e-archive", [], outputs, kind="archive")
    group["source_commit"] = data.get("measured_source")
    groups.append(group)


def collect_e(archive: Path, repo: Path, mappings: dict[str, Path]) -> list[dict]:
    archive = Path(archive).resolve()
    roots = _roots(archive, repo, mappings)
    directories = {p.parent for p in archive.rglob("provenance.json")}
    directories.update(p.parent for p in archive.rglob("success.json"))
    directories.update(p.parent.parent for p in archive.rglob("logs/command.json"))
    groups = []
    for directory in sorted(directories):
        group = extract_run(directory, roots, mappings)
        group["final"] = _final(group["group_id"])
        if directory.name == "initial-classification":
            for item in group["outputs"]:
                path = Path(roots[item["root"]]) / item["path"]
                if not path.exists() and path.is_relative_to(directory):
                    migrated = directory.parent / path.relative_to(directory)
                    if migrated.exists():
                        item.update(reference(migrated, roots, item["sha256"]))
        groups.append(group)
    apply_selection(groups, selected_runs(archive, roots, mappings, FAMILIES), FAMILIES, roots)
    for group in groups:
        if not group["final"] and group["status"] == "success":
            group["status"] = "superseded"
    _frozen(groups, archive)
    _registries(groups, archive, roots, mappings)
    _errors(groups, archive)
    _scripts(groups, archive)
    _archive_group(groups, archive)
    ids = {g["group_id"] for g in groups}
    for group in groups:
        parent = Path(group["group_id"]).parent.as_posix()
        if parent in ids:
            group["parent_group_id"] = parent
        if group.get("final"):
            group["report_refs"].append("../docs/eval/2026-09-30-final-evaluation.md")
    return groups


def counts_e(groups):
    final = [g for g in groups if g.get("final") and g["status"] == "success"]
    ids = {g["group_id"] for g in final}
    result = {}
    for name in ("spelling_subruns", "learning_subruns", "interaction_subruns",
                 "quality_runs", "updates_runs"):
        result[name] = sum(g.get("cohort") == name for g in final)
    result["current_errors"] = next((g["cases"] for g in final
                                     if g["group_id"] == "e-batch/errors/current-140"), 0)
    result["historical_errors"] = next((g["cases"] for g in final
                                        if g["group_id"] == "e-batch/errors/original-140-retested"), 0)
    result["accepted_gates"] = sum(n.startswith("e-batch/gates/commands/accepted/") for n in ids)
    result["preserved_binaries"] = sum(r.get("artifact_kind") == "executable"
        for g in final if g["group_id"] == "e-archive" for r in g["outputs"])
    perf = [g for g in final if g["group_id"].startswith("e-batch/performance/commands/")]
    result["bench_commands"] = sum(g["group_id"].split('/')[-1].startswith('bench-') for g in perf)
    result["memory_commands"] = sum(g["group_id"].split('/')[-1].startswith('memory-') for g in perf)
    result["highwater_commands"] = sum(g["group_id"].split('/')[-1].startswith('highwater-') for g in perf)
    return result
