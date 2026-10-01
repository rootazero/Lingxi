"""D 最终 v3 与原始尝试分开索引。"""
from pathlib import Path
from .evidence_extract import extract_run


MEASUREMENTS = {f"{name}-{scheme}-v3" for name in
                ("hand-cold", "hand-learn", "long-48", "long-96")
                for scheme in ("quanpin", "xiaohe")}
GENERATIONS = {f"{name}-v3-{repeat}" for name in
               ("neighbor-q", "neighbor-x", "fuzzy") for repeat in (1, 2)}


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
        if not group["final"] and group["status"] == "success":
            group["status"] = "superseded"
        if group["final"]:
            group["report_refs"] = ["docs/eval/2026-09-30-evaluation-reproducibility.md"]
        groups.append(group)
    ids = {g["group_id"] for g in groups}
    for group in groups:
        parent = Path(group["group_id"]).parent.as_posix()
        if parent in ids:
            group["parent_group_id"] = parent
    return groups
