"""离线实验入口；错误以非零退出报告。"""
import argparse
import json
from pathlib import Path
import sys
from .json_io import load_json
from .manifest import load_manifest, validate_inputs, local_path


def main(argv=None):
    parser = argparse.ArgumentParser(prog="lingxi_experiments")
    commands = parser.add_subparsers(dest="command", required=True)
    validate = commands.add_parser("validate", help="验证输入角色、配置与哈希")
    validate.add_argument("--config", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        config = args.config.resolve()
        source = load_json(config)
        if not isinstance(source, dict) or "manifest" not in source:
            raise ValueError("missing manifest")
        manifest = load_manifest(local_path(config.parent, source["manifest"]))
        inputs = validate_inputs(manifest, config)
        print(json.dumps({"schema_version": 1, "status": "valid",
                          "datasets": [d.id for d in inputs.datasets],
                          "input_files": len(inputs.hashes)}, ensure_ascii=False))
        return 0
    except (ValueError, OSError, TypeError, KeyError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
