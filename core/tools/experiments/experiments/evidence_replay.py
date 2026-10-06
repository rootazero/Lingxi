"""明确重放历史typed/canonical语义；只使用新配置、构建和输出。"""
import argparse
from pathlib import Path
import subprocess
from .cli import _inputs
from .json_io import load_json
from .models import RunConfig
from .provenance import load_build
from .runner import run


def replay_run(config, build_record, output, *, dataset, scheme, variant, executor=subprocess.run):
    if variant not in ("typed", "canonical"):
        raise ValueError("unknown replay variant")
    inputs = _inputs(Path(config))
    source = load_json(build_record)
    record = load_build(Path(build_record), Path(source["repo"]))
    request = RunConfig(dataset, scheme, inputs.config["learning_mode"],
                        inputs.config["engine_tunes"], inputs.config.get("learner_config", {}),
                        inputs.config["seed"], variant)
    return run(request, inputs, record, Path(output), executor=executor)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("config", "build-record", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--dataset", required=True)
    parser.add_argument("--scheme", choices=("quanpin", "xiaohe"), required=True)
    parser.add_argument("--variant", choices=("typed", "canonical"), required=True)
    args = parser.parse_args(argv)
    try:
        replay_run(args.config, args.build_record, args.output, dataset=args.dataset,
                   scheme=args.scheme, variant=args.variant)
        print("replayed:", args.variant, args.scheme, args.dataset)
        return 0
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        print("replay error:", error)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
