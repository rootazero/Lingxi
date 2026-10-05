"""独立目录运行与严格身份恢复；success 最后写入。"""
from dataclasses import asdict
from pathlib import Path
import shutil
import subprocess
from .json_io import load_json, verify_hash, sha256, write_json
from .manifest import validate_output
from .provenance import verify_build
from .process import execute
from .rows import read_rows, annotations
from .tuning import validate_tunes, validate_learner
from .summary import summarize


def _check_hashes(inputs, record):
    for path, digest in inputs.hashes.items():
        verify_hash(path, digest)
    verify_build(record, Path(record.data["repo"]))


def _identity(config, inputs, record):
    return {"schema_version": 1, "run": asdict(config), "build_sha256": sha256(record.path),
            "inputs": {str(path): digest for path, digest in sorted(inputs.hashes.items())},
            "source_commit": record.data["source_commit"], "recipe_version": inputs.config["recipe_version"],
            "latency_constraint": "serial subprocess; caller must exclude concurrent build/scan"}


def _resume(output, identity):
    success = load_json(output/"success.json")
    if success.get("identity") != identity:
        raise ValueError("resume identity mismatch")
    hashes = success.get("artifacts")
    if not isinstance(hashes, dict) or not {"report.json", "report.md", "provenance.json"}.issubset(hashes):
        raise ValueError("incomplete success artifacts")
    for relative, digest in hashes.items():
        path = (output/relative).resolve()
        if output not in path.parents:
            raise ValueError("invalid success artifact path")
        verify_hash(path, digest)
    return success


def _arguments(config, inputs, record, output, dataset):
    binary = record.data["binaries"]["lingxi"]["path"]
    data_path = dataset.path
    if config.variant == "canonical":
        rows = read_rows(dataset.path)
        readings = annotations(dataset, rows)
        if not readings:
            raise ValueError("canonical variant requires complete readings")
        data_path = output/"canonical.tsv"
        data_path.write_text("".join(r["sentence"]+"\t"+readings[r["data_row"]]["canonical_quanpin"]+"\t"
                                    +readings[r["data_row"]]["canonical_xiaohe"]+"\n" for r in rows), encoding="utf-8")
    argv = [binary, "eval", "--set", str(data_path), "--dict", str(inputs.dictionary), "--scheme", config.scheme,
            "--report", str(output/"report.md"), "--report-json", str(output/"report.json")]
    if dataset.readings:
        argv += ["--readings", str(dataset.readings)]
    for name, value in sorted(config.engine_tunes.items()):
        argv += ["--tune", f"{name}={value}"]
    if config.learning_mode == "learn":
        argv += ["--learn", str(output/"learner")]
    elif config.learning_mode == "learner":
        shutil.copytree(inputs.learner, output/"learner")
        argv += ["--learner", str(output/"learner")]
    if config.learning_mode != "cold":
        write_json(output/"learner-config.json", {"schema_version": 1, **config.learner_config})
        argv += ["--learner-config", str(output/"learner-config.json")]
    return argv


def _validate_report(output, config, expected):
    report = load_json(output/"report.json")
    if report.get("schema_version") != 1 or report.get("scheme") != config.scheme:
        raise ValueError("invalid CLI report schema/scheme")
    summarize(report, [])
    for source in report["passes"]:
        actual = [(r["data_row"],r["reference"],r["typed_keys"]) for r in source["cases"]]
        if actual != expected:
            raise ValueError("report case identity mismatch")
    required_kinds = ["cold","learned"] if config.learning_mode=="learn" else ["eval"]
    if [p["kind"] for p in report["passes"]] != required_kinds:
        raise ValueError("report learning pass mismatch")


def run(config, inputs, build_record, output, *, executor=subprocess.run, resume=False):
    validate_tunes(config.engine_tunes)
    validate_learner(config.learner_config)
    if config.learning_mode != inputs.config["learning_mode"] or config.variant not in ("typed", "canonical"):
        raise ValueError("run learning_mode/variant mismatch")
    if config.learning_mode == "cold" and config.learner_config:
        raise ValueError("learner configuration requires learning")
    dataset = next((d for d in inputs.datasets if d.id == config.dataset), None)
    if dataset is None or config.scheme not in inputs.config["schemes"] or config.scheme not in dataset.applicable_schemes:
        raise ValueError("run dataset/scheme not validated")
    output = validate_output(inputs, output)
    if output == build_record.path.parent or output in build_record.path.parents:
        raise ValueError("output conflicts with build")
    _check_hashes(inputs, build_record)
    identity = _identity(config, inputs, build_record)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        if resume and (output/"success.json").is_file():
            return _resume(output, identity)
        raise ValueError("run directory nonempty; retry in a fresh directory")
    output.mkdir(parents=True, exist_ok=True)
    write_json(output/"provenance.json", identity)
    try:
        argv = _arguments(config, inputs, build_record, output, dataset)
        runtime = {p:sha256(p) for p in (output/"canonical.tsv", output/"learner-config.json") if p.exists()}
        expected_rows = read_rows(Path(argv[argv.index("--set")+1]))
        expected = [(r["data_row"],r["sentence"],r[config.scheme]) for r in expected_rows]
        write_json(output/"runtime-inputs.json", {str(p.relative_to(output)):digest for p,digest in runtime.items()})
        execute(argv, Path(build_record.data["repo"]), output/"logs", executor)
        for path, digest in runtime.items():
            verify_hash(path, digest)
        _check_hashes(inputs, build_record)
        _validate_report(output, config, expected)
        _check_hashes(inputs, build_record)
        artifacts = {str(path.relative_to(output)): sha256(path) for path in sorted(output.rglob("*")) if path.is_file()}
        if "report.md" not in artifacts:
            raise ValueError("missing Markdown report")
        result = {"schema_version": 1, "identity": identity, "artifacts": artifacts,
                  "teaching_hashes": {name: artifacts.get("learner/"+name) for name in ("words.tsv", "counts.tsv", "ngram.tsv")}}
        write_json(output/"success.json", result)
        return result
    except (OSError, ValueError, TypeError, KeyError) as error:
        write_json(output/"failure.json", {"schema_version": 1, "identity": identity, "error": str(error)})
        raise
