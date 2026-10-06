"""从原index/matrix选择最终运行，目录名不代替选择证据。"""
from pathlib import Path
from .evidence_extract import reference
from .evidence_paths import map_path
from .json_io import load_json, verify_hash


def _record(path, archive):
    expected = None
    success = path.parent / "success.json"
    if success.is_file():
        expected = load_json(success).get("artifacts", {}).get(path.name)
    manifest = archive / "archive-manifest.json"
    if expected is None and manifest.is_file():
        expected = load_json(manifest).get("artifacts", {}).get(path.relative_to(archive).as_posix())
    return reference(path, {"ARCHIVE": archive}, expected)


def _directory(value, parent, archive, roots, mappings):
    raw = Path(value)
    if ".." in raw.parts:
        raise ValueError("selected directory contains traversal")
    if raw.is_absolute():
        path = map_path(str(raw), mappings, tuple(roots.values()))
    else:
        path = (parent / raw).resolve()
    if not path.is_relative_to(archive):
        raise ValueError("selected run outside archive")
    return path


def selected_runs(archive, roots, mappings, families):
    choices = {}
    for prefix, cohort, filename in families:
        path = archive / prefix / filename
        if not path.is_file():
            continue
        data = load_json(path)
        rows = list(data.values()) if isinstance(data, dict) else data
        record = _record(path, archive)
        parent = load_json(path.parent / "success.json") if (path.parent / "success.json").is_file() else {}
        for number, row in enumerate(rows, 1):
            directory = _directory(row.get("directory", row.get("name")), path.parent,
                                   archive, roots, mappings)
            name = directory.relative_to(archive).as_posix()
            if name in choices:
                raise ValueError("duplicate final selection")
            expected = row.get("success_sha256", parent.get("artifacts", {}).get(
                directory.relative_to(path.parent).as_posix() + "/success.json"))
            if expected is not None:
                verify_hash(directory / "success.json", expected)
            config = row.get("config")
            if config is None:
                config = {k: row[k] for k in ("dataset", "scheme") if k in row}
                config.update({new: row[old] for old, new in
                               (("mode", "learning_mode"), ("flags", "engine_tunes")) if old in row})
            choices[name] = {"cohort": cohort, "record": record, "row": number,
                             "config": config, "complete_config": "config" in row,
                             "success_sha256": expected}
    return choices


def _check_config(group, expected, complete):
    effective = (group.get("config") or {}).get("effective", {})
    if "dataset" in effective:
        for name, value in expected.items():
            if name == "engine_tunes" and not complete:
                if any(effective.get(name, {}).get(k) != v for k, v in value.items()):
                    raise ValueError("selected configuration override mismatch")
            elif effective.get(name) != value:
                raise ValueError("final selection configuration identity mismatch")
        return
    if not group["commands"] or "scheme" not in expected:
        return
    argv = group["commands"][0]["public"]["argv"]
    if "--scheme" not in argv or argv[argv.index("--scheme") + 1] != expected["scheme"]:
        raise ValueError("selected command scheme mismatch")
    tunes = {argv[i + 1].split("=", 1)[0]: argv[i + 1].split("=", 1)[1]
             for i, value in enumerate(argv[:-1]) if value == "--tune" and "=" in argv[i + 1]}
    if any(name not in tunes or float(tunes[name]) != float(value)
           for name, value in expected.get("engine_tunes", {}).items()):
        raise ValueError("selected command parameter mismatch")


def apply_selection(groups, choices, families, roots):
    by_id = {group["group_id"]: group for group in groups}
    if choices.keys() - by_id.keys():
        raise ValueError("selected final run missing")
    for group in groups:
        name = group["group_id"]
        if any(name.startswith(prefix + "/") for prefix, _, _ in families):
            group["final"] = name in choices
        if name not in choices:
            continue
        choice = choices[name]
        _check_config(group, choice["config"], choice["complete_config"])
        group["cohort"] = choice["cohort"]
        group["selection"] = {k: choice[k] for k in ("record", "row")}
        if choice["success_sha256"] is not None:
            group["selection"]["success"] = reference(
                Path(roots["ARCHIVE"]) / name / "success.json", roots, choice["success_sha256"])
