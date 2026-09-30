"""离线实验入口；错误以非零退出报告。"""
import argparse
import json
from pathlib import Path
import sys
import subprocess
from .json_io import load_json
from .manifest import load_manifest, validate_inputs, local_path
from .models import RunConfig
from .provenance import build, load_build
from .runner import run


def _inputs(config):
    config = config.resolve()
    source = load_json(config)
    if not isinstance(source, dict) or "manifest" not in source:
        raise ValueError("missing manifest")
    manifest = load_manifest(local_path(config.parent, source["manifest"]))
    return validate_inputs(manifest, config)


def main(argv=None):
    parser = argparse.ArgumentParser(prog="lingxi_experiments")
    commands = parser.add_subparsers(dest="command", required=True)
    validate = commands.add_parser("validate", help="验证输入角色、配置与哈希")
    validate.add_argument("--config", type=Path, required=True)
    builder = commands.add_parser("build", help="从干净源码执行隔离离线构建")
    builder.add_argument("--repo", type=Path, default=Path.cwd())
    builder.add_argument("--output", type=Path, required=True)
    runner = commands.add_parser("run", help="运行一个已校验的集合和方案")
    runner.add_argument("--config", type=Path, required=True)
    runner.add_argument("--build-record", type=Path, required=True)
    runner.add_argument("--output", type=Path, required=True)
    runner.add_argument("--dataset", required=True)
    runner.add_argument("--scheme", choices=("quanpin", "xiaohe"), required=True)
    runner.add_argument("--resume", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.command == "build":
            record = build(args.repo, args.output)
            result = {"schema_version": 1, "build_record": str(record.path)}
        else:
            inputs = _inputs(args.config)
            if args.command == "validate":
                result = {"schema_version": 1, "status": "valid", "datasets": [d.id for d in inputs.datasets],
                          "input_files": len(inputs.hashes)}
            else:
                source = load_json(args.build_record)
                record = load_build(args.build_record, Path(source["repo"]))
                config = RunConfig(args.dataset, args.scheme, inputs.config["learning_mode"],
                                   inputs.config["engine_tunes"], inputs.config.get("learner_config", {}), inputs.config["seed"])
                run(config, inputs, record, args.output, resume=args.resume)
                result = {"schema_version": 1, "status": "success", "output": str(args.output.resolve())}
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except (ValueError, OSError, TypeError, KeyError, subprocess.SubprocessError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
