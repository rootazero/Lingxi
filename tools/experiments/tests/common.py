"""临时源码、构建与数据固定件；外部素材不进入测试。"""
import json
from pathlib import Path
import subprocess
from lingxi_experiments.json_io import sha256


def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True).stdout.strip()


def repository(root):
    repo = root/"source with spaces"
    repo.mkdir()
    git(repo, "init", "-q")
    git(repo, "config", "user.name", "Test")
    git(repo, "config", "user.email", "test@example.invalid")
    (repo/"Cargo.lock").write_text("# fixture\n")
    (repo/"source.rs").write_text("// source\n")
    (repo/".gitignore").write_text("data/\ntarget/\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "fixture")
    return repo


def fake_build(argv, **kwargs):
    target = Path(argv[argv.index("--target-dir")+1])/"release"
    target.mkdir(parents=True)
    for name in ("lingxi", "lx-build"):
        binary = target/name
        binary.write_text("#!/bin/sh\nexit 0\n")
        binary.chmod(0o755)
    return subprocess.CompletedProcess(argv, 0, "built fixture\n", "")


def inputs(root, mode="cold"):
    from lingxi_experiments.manifest import load_manifest, validate_inputs
    data = root/"输入 数据.tsv"
    data.write_text("好的\thaode\thcde\n")
    dictionary = root/"dictionary.lx"
    dictionary.write_bytes(b"fixture dictionary")
    manifest = root/"manifest.json"
    manifest.write_text(json.dumps({"schema_version": 1, "datasets": [{"id": "tiny",
        "path": data.name, "sha256": sha256(data), "readings": None, "readings_sha256": None,
        "role": "development", "input_kind": "canonical", "applicable_schemes": ["quanpin", "xiaohe"], "subsets": []}]}))
    config = root/"config.json"
    request = {"schema_version": 1, "recipe_version": 1, "manifest": manifest.name,
        "dict": {"path": dictionary.name, "sha256": sha256(dictionary)}, "datasets": ["tiny"],
        "schemes": ["quanpin"], "purpose": "scan", "learning_mode": mode,
        "engine_tunes": {}, "seed": 20260930}
    if mode == "learner":
        source = root/"source learner"
        source.mkdir()
        hashes = {}
        for name in ("words.tsv", "counts.tsv", "ngram.tsv"):
            (source/name).write_text("# fixture\n")
            hashes[name] = sha256(source/name)
        request["learner"] = {"path": source.name, "hashes": hashes}
    config.write_text(json.dumps(request))
    return validate_inputs(load_manifest(manifest), config)


def fake_eval(argv, **kwargs):
    output = Path(argv[argv.index("--report-json")+1])
    from lingxi_experiments.rows import read_rows
    from lingxi_experiments.summary import totals
    from lingxi_experiments.grid import DEFAULTS
    scheme = argv[argv.index("--scheme")+1]
    rows = read_rows(Path(argv[argv.index("--set")+1]))
    cases = [dict(data_row=r["data_row"],physical_line=r["physical_line"],reference=r["sentence"],
                  hypothesis=r["sentence"],typed_keys=r[scheme],matched=len(r["sentence"]),ref_chars=len(r["sentence"]),
                  exact=True,status="evaluated",reason=None,canonical_keys=None,teaching=None) for r in rows]
    engine = {n:v for n,v in DEFAULTS.items() if n.endswith("_penalty")}
    for i,arg in enumerate(argv):
        if arg == "--tune":
            name,value = argv[i+1].split("=")
            engine[name] = float(value)
    kinds = ["cold","learned"] if "--learn" in argv else ["eval"]
    learner_config = {"personal_k":8,"personal_mu_cap":.5}
    if "--learner-config" in argv:
        learner_config.update(json.loads(Path(argv[argv.index("--learner-config")+1]).read_text()))
    output.write_text(json.dumps({"schema_version": 1, "scheme": scheme,
        "engine_config":engine, "learner_config":learner_config,
        "passes": [dict(kind=k,totals=totals(cases),cases=cases) for k in kinds]}))
    Path(argv[argv.index("--report")+1]).write_text("# fixture result\n")
    if "--learn" in argv:
        learner = Path(argv[argv.index("--learn")+1])
        learner.mkdir()
        for name in ("words.tsv", "counts.tsv", "ngram.tsv"):
            (learner/name).write_text("# taught fixture\n")
    return subprocess.CompletedProcess(argv, 0, "eval fixture\n", "")
