"""历史索引独立入口：只读归档，不调用实验 run/build。"""
import argparse
from pathlib import Path
import subprocess
from .evidence_d import collect_d, MEASUREMENTS, GENERATIONS
from .evidence_publish import publish_index, materialize_config
from .evidence_verify import verify_index
from .json_io import load_json, write_json


def roots_for(archive, repo, mappings):
    roots = {"ARCHIVE": Path(archive).resolve(), "REPO": Path(repo).resolve()}
    for i, path in enumerate(sorted(set(Path(p).resolve() for p in mappings.values()))):
        if not any(path.is_relative_to(root) for root in roots.values()):
            roots[f"EXTERNAL_{i}"] = path
    return roots


def coverage_d(groups):
    final = [g for g in groups if g.get("final") and g["status"] == "success"]
    ids = {g["group_id"] for g in final}
    counts = {"measurements": len(ids & {"experiments/" + n for n in MEASUREMENTS}),
              "generations": len(ids & {"experiments/" + n for n in GENERATIONS}),
              "spelling_subruns": sum("fixture-v3/spelling-matrix/subrun-" in n for n in ids),
              "learning_subruns": sum("fixture-v3/learning-matrix/subrun-" in n for n in ids)}
    return {"expected": {"measurements": 8, "generations": 6,
                         "spelling_subruns": 12, "learning_subruns": 150}, "observed": counts}


def _parser():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    extract = sub.add_parser("extract")
    extract.add_argument("--batch", choices=("d", "e"), required=True)
    for name in ("repo", "archive", "mapping", "output"):
        extract.add_argument("--" + name, type=Path, required=True)
    verify = sub.add_parser("verify")
    for name in ("index", "roots", "report"):
        verify.add_argument("--" + name, type=Path, required=True)
    verify.add_argument("--scope", choices=("public", "full"), required=True)
    materialize = sub.add_parser("materialize")
    for name in ("config", "roots", "output"):
        materialize.add_argument("--" + name, type=Path, required=True)
    return parser


def _extract(args):
    if args.batch != "d":
        raise ValueError("unsupported batch until E adapter is implemented")
    mappings = {k: Path(v) for k, v in load_json(args.mapping).items()}
    roots = roots_for(args.archive, args.repo, mappings)
    groups = collect_d(args.archive, args.repo, mappings)
    source = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=args.repo, text=True).strip()
    index = {"schema_version": 1, "batch": args.batch,
             "generated_from": {"tool_source_commit": source},
             "roots": {name: "repository checkout" if name == "REPO" else "local evidence/input root"
                       for name in roots}, "groups": groups, "coverage": coverage_d(groups)}
    publish_index(index, args.output)
    return len(groups)


def main(argv=None):
    args = _parser().parse_args(argv)
    try:
        if args.command == "extract":
            print("indexed groups:", _extract(args))
        elif args.command == "verify":
            roots = {k: Path(v) for k, v in load_json(args.roots).items()}
            roots.setdefault("INDEX", args.index.parent)
            result = verify_index(load_json(args.index), roots, scope=args.scope)
            write_json(args.report, result)
            print("verified:", result["ok"], "references:", result["checked_references"])
            return 0 if result["ok"] else 1
        else:
            print(materialize_config(load_json(args.config), load_json(args.roots), args.output))
        return 0
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print("evidence error:", error)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
