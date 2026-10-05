"""原创、完整的磁盘证据固定件；不使用外部词库。"""
import json
from pathlib import Path
from lingxi_experiments.json_io import sha256


def put(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False))
    return path


def run_fixture(root, name="hand-cold-quanpin-v3", scheme="quanpin", role="acceptance"):
    archive = root / "archive"
    directory = archive / "experiments" / name
    config = put(archive / "experiments/config.json", {"schema_version": 1,
                 "datasets": ["original"], "schemes": ["quanpin", "xiaohe"],
                 "purpose": "acceptance", "engine_tunes": {}, "seed": 20260930})
    original = "/old/source/data/experiments/config.json"
    provenance = {"schema_version": 1, "source_commit": "a" * 40,
                  "run": {"dataset": "original", "scheme": scheme, "role": role},
                  "inputs": {original: sha256(config)}}
    put(directory / "provenance.json", provenance)
    put(directory / "logs/command.json", {"argv": ["lingxi", "eval", "--scheme", scheme],
                                          "cwd": "/old/source", "exit_code": 0})
    put(directory / "report.json", {"scheme": scheme, "engine_config": {"beam_width": 8},
                                     "learner_config": {"personal_k": 8}})
    artifacts = {str(p.relative_to(directory)): sha256(p) for p in directory.rglob('*')
                 if p.is_file()}
    put(directory / "success.json", {"identity": provenance, "artifacts": artifacts,
                                      "teaching_hashes": {}})
    roots = {"ARCHIVE": archive.resolve(), "REPO": root.resolve()}
    mappings = {"/old/source/data/experiments": archive / "experiments",
                "/old/source": root}
    return directory, roots, mappings
