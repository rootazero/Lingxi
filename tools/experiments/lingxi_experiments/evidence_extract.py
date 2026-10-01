"""只读提取磁盘收据；期望 SHA 来自原收据而非当前产物。"""
from pathlib import Path
from .evidence_paths import map_path, public_argument
from .json_io import load_json, sha256
from .evidence_manifest import manifest_config, config_paths


def reference(path, roots, expected=None):
    path = Path(path).resolve()
    for name, root in sorted(roots.items(), key=lambda item: len(str(item[1])), reverse=True):
        root = Path(root).resolve()
        if path.is_relative_to(root):
            return {"root": name, "path": path.relative_to(root).as_posix(),
                    "sha256": expected if expected is not None else sha256(path),
                    "availability": "repository" if name == "REPO" else "local"}
    raise ValueError(f"unregistered local evidence: {path}")


def symbols_for(mappings, roots):
    result = {}
    for original, target in mappings.items():
        target = Path(target).resolve()
        for name, root in sorted(roots.items(), key=lambda item: len(str(item[1])), reverse=True):
            if target.is_relative_to(Path(root).resolve()):
                suffix = target.relative_to(Path(root).resolve()).as_posix()
                result[original] = "${" + name + "}" + ("/" + suffix if suffix != "." else "")
                break
        else:
            raise ValueError("mapping target outside registered roots")
    return result


def public_value(value, symbols):
    if isinstance(value, dict):
        return {public_argument(k, symbols): public_value(v, symbols) for k, v in value.items()}
    if isinstance(value, list):
        return [public_value(v, symbols) for v in value]
    return public_argument(value, symbols) if isinstance(value, str) else value


def _optional(path):
    return load_json(path) if path.is_file() else {}


def _resolve(original, roots, mappings):
    return map_path(original, mappings, tuple(roots.values()))


def _commands(directory, roots, symbols):
    paths = [directory / "logs/command.json", directory / "command.json"]
    result = []
    for path in paths:
        if path.is_file():
            data = load_json(path)
            if not isinstance(data.get("argv"), list) or not data["argv"]:
                raise ValueError("empty historical command")
            result.append({"original": reference(path, roots),
                           "public": public_value(data, symbols),
                           "representation": "machine roots replaced; original bytes retained"})
    return result


def _inputs(provenance, roots, mappings):
    result = []
    for original, expected in provenance.get("inputs", {}).items():
        path = _resolve(original, roots, mappings)
        item = reference(path, roots, expected)
        item["role"] = provenance.get("role", provenance.get("run", {}).get("role"))
        result.append(item)
    return result


def _source_learner(inputs):
    names = {"words.tsv", "counts.tsv", "ngram.tsv"}
    tables = [item for item in inputs if Path(item["path"]).name in names]
    parents = {(item["root"], Path(item["path"]).parent.as_posix()) for item in tables}
    if len(parents) != 1 or {Path(item["path"]).name for item in tables} != names:
        raise ValueError("mounted subrun lacks unique three-file source learning identity")
    root, parent = next(iter(parents))
    return {"path": "${" + root + "}/" + parent,
            "hashes": {Path(item["path"]).name: item["sha256"] for item in tables}}


def _config(inputs, run, roots, symbols, mappings):
    for item in inputs:
        path = Path(roots[item["root"]]) / item["path"]
        if path.suffix == ".json" and path.is_file():
            data = load_json(path)
            if isinstance(data, dict) and "datasets" in data and "engine_tunes" in data:
                value = config_paths(public_value(data, symbols), data, path, roots, mappings)
                if run.get("scheme") in ("quanpin", "xiaohe") and run.get("dataset"):
                    value["datasets"] = [run["dataset"]]
                    value["schemes"] = [run["scheme"]]
                    value.pop("grid", None)
                    for field in ("engine_tunes", "learner_config", "learning_mode", "seed"):
                        if field in run:
                            value[field] = run[field]
                    if run.get("learning_mode") == "learner":
                        value["learner"] = _source_learner(inputs)
                    else:
                        value.pop("learner", None)
                if value.get("learning_mode") == "cold":
                    value.pop("learner_config", None)
                    value.pop("learner", None)
                result = {"original": item, "effective": run, "value": value,
                          "origin": "original-config"}
                manifest = manifest_config(data, path, inputs, roots, mappings)
                if manifest is not None:
                    result["manifest"] = manifest
                return result
    return {"original": None, "effective": run, "value": None,
            "origin": "command-defined", "not_applicable": {
                "original": "No independent config in input receipts; see full command/script",
                "value": "No independent config"}}


def _build(provenance, roots, mappings, symbols, commands):
    expected = provenance.get("build_sha256")
    executable = commands[0]["public"]["argv"][0] if commands else None
    archive = Path(roots["ARCHIVE"])
    paths = list((archive / "experiments").glob("build*/build.json"))
    paths += list((archive / "e-batch").glob("build*/build.json"))
    for path in sorted(paths):
        data = load_json(path)
        public = public_value(data, symbols)
        binaries = public.get("binaries", {})
        matched = expected == sha256(path) if expected else any(
            executable == b.get("path") for b in binaries.values())
        if matched:
            refs = [reference(_resolve(b["path"], roots, mappings), roots, b["sha256"])
                    for b in data.get("binaries", {}).values()]
            return {"record": reference(path, roots, expected), "identity": public,
                    "binaries": refs}
    if expected:
        raise ValueError(f"referenced build receipt not found: {expected}")
    return None


def _outputs(directory, receipt, roots):
    result = [reference(directory / rel, roots, expected)
              for rel, expected in receipt.get("artifacts", {}).items()]
    for name in ("provenance.json", "success.json", "failure.json", "build.json",
                 "build-success.json", "logs/command.json", "command.json"):
        path = directory / name
        if path.is_file():
            item = reference(path, roots)
            if not any((old["root"], old["path"]) == (item["root"], item["path"]) for old in result):
                result.append(item)
    for name, expected in receipt.get("teaching_hashes", {}).items():
        if expected is not None:
            result.append(reference(directory / "learner" / name, roots, expected))
    return result


def extract_run(directory: Path, roots: dict, mappings: dict[str, Path]) -> dict:
    directory = Path(directory).resolve()
    symbols = symbols_for(mappings, roots)
    provenance = _optional(directory / "provenance.json")
    receipt = _optional(directory / "success.json")
    recorded = receipt.get("identity", receipt.get("provenance"))
    if recorded is not None and recorded != provenance:
        raise ValueError("success/provenance identity mismatch")
    inputs = _inputs(provenance, roots, mappings)
    commands = _commands(directory, roots, symbols)
    build = _build(provenance, roots, mappings, symbols, commands)
    run = public_value(provenance.get("run", {}), symbols)
    report = _optional(directory / "report.json")
    run["reported_engine_config"] = report.get("engine_config")
    run["reported_learner_config"] = report.get("learner_config")
    group_id = directory.relative_to(Path(roots["ARCHIVE"]).resolve()).as_posix()
    return {"group_id": group_id, "kind": "generation" if "parent" in provenance else "measurement",
            "status": "success" if receipt else
                      ("failure" if (directory / "failure.json").is_file() else "missing_evidence"),
            "scheme": provenance.get("run", {}).get("scheme", "not-applicable"),
            "parent_group_id": None, "config": _config(inputs, run, roots, symbols, mappings),
            "commands": commands, "build": build, "inputs": inputs,
            "outputs": _outputs(directory, receipt, roots), "report_refs": [],
            "source_commit": provenance.get("source_commit"),
            "reproduction": reproduction(run),
            "not_applicable": {"parent_group_id": "independent run; matrix grouping assigned by adapter",
                               "build": "No build receipt in this recording"}}


def reproduction(run):
    result = {"policy": "fresh source checkout, materialized config, new build and replay output"}
    if run.get("dataset") and run.get("scheme") in ("quanpin", "xiaohe"):
        variant = run.get("variant", "typed")
        if variant not in ("typed", "canonical"):
            raise ValueError("unknown historical variant")
        result.update(variant=variant, argv=["python3", "-m", "lingxi_experiments.evidence_replay",
            "--config", "<new-config>", "--build-record", "<new-build-record>",
            "--output", "<new-run>", "--dataset", run["dataset"],
            "--scheme", run["scheme"], "--variant", variant])
    return result


def auxiliary_group(group_id, commands, outputs, *, kind="check", status="success"):
    return {"group_id": group_id, "kind": kind, "status": status, "final": True,
            "scheme": "not-applicable", "parent_group_id": None, "config": None,
            "commands": commands, "build": None, "inputs": [], "outputs": outputs,
            "report_refs": [], "reproduction": {"policy": "see retained commands and scripts"},
            "not_applicable": {"parent_group_id": "independent recording",
                               "config": "command/script-defined", "build": "see parent build evidence"}}
