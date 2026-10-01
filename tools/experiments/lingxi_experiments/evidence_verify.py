"""区分公开元数据核验与完整本地字节核验。"""
from pathlib import Path
from .evidence_models import validate_index
from .json_io import sha256
from .evidence_d import MEASUREMENTS, GENERATIONS


def references(value):
    if isinstance(value, dict):
        if {"root", "path", "sha256"} <= value.keys():
            yield value
        else:
            for child in value.values():
                yield from references(child)
    elif isinstance(value, list):
        for child in value:
            yield from references(child)


def local_reference(item, roots):
    root = Path(roots[item["root"]]).resolve()
    raw = Path(item["path"])
    if raw.is_absolute() or ".." in raw.parts:
        raise ValueError("relative evidence reference escapes root")
    path = (root / raw).resolve()
    if not path.is_relative_to(root):
        raise ValueError("evidence symlink escapes root")
    return path


def _actual_d(groups):
    ids = {g["group_id"] for g in groups if g.get("final") and g["status"] == "success"}
    return {"measurements": len(ids & {"experiments/" + n for n in MEASUREMENTS}),
            "generations": len(ids & {"experiments/" + n for n in GENERATIONS}),
            "spelling_subruns": sum("fixture-v3/spelling-matrix/subrun-" in n for n in ids),
            "learning_subruns": sum("fixture-v3/learning-matrix/subrun-" in n for n in ids)}


def verify_index(index: dict, roots: dict, *, scope: str) -> dict:
    validate_index(index)
    if scope not in ("public", "full"):
        raise ValueError("unknown verification scope")
    result = {"ok": True, "scope": scope, "missing": [], "mismatches": [],
              "coverage": index["coverage"], "checked_references": 0}
    expected = index["coverage"].get("expected", {})
    observed = index["coverage"].get("observed", {})
    actual = _actual_d(index["groups"]) if index["batch"] == "d" else {}
    for name, count in expected.items():
        if observed.get(name) != count or (name in actual and actual[name] != count):
            result["mismatches"].append({"path": "coverage/" + name,
                                         "expected": count, "actual": actual.get(name, observed.get(name))})
    seen = set()
    for item in references(index):
        if scope == "public" and item.get("availability") != "published":
            continue
        identity = (item["root"], item["path"], item["sha256"])
        if identity in seen:
            continue
        seen.add(identity)
        if item["root"] not in roots:
            result["missing"].append({"root": item["root"], "path": item["path"]})
            continue
        path = local_reference(item, roots)
        if not path.is_file():
            result["missing"].append({"root": item["root"], "path": item["path"]})
        elif sha256(path) != item["sha256"]:
            result["mismatches"].append({"root": item["root"], "path": item["path"],
                                         "expected": item["sha256"], "actual": sha256(path)})
        result["checked_references"] += 1
    result["ok"] = not result["missing"] and not result["mismatches"]
    return result
