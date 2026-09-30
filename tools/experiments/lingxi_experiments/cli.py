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
from .scan import scan
from .reporting import dataset_summary
from .summary import write_summary
from .manifest import validate_output
from .generation import generate


def _inputs(config):
    config = config.resolve()
    source = load_json(config)
    if not isinstance(source, dict) or "manifest" not in source:
        raise ValueError("missing manifest")
    manifest = load_manifest(local_path(config.parent, source["manifest"]))
    return validate_inputs(manifest, config)


def _parser():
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
    scanner = commands.add_parser("scan", help="仅在开发集执行串行冻结网格")
    scanner.add_argument("--config",type=Path,required=True)
    scanner.add_argument("--build-record",type=Path,required=True)
    scanner.add_argument("--output",type=Path,required=True)
    scanner.add_argument("--resume",action="store_true")
    summarizer = commands.add_parser("summarize",help="核对单次运行并生成子集 CSV/Markdown")
    summarizer.add_argument("--config",type=Path,required=True)
    summarizer.add_argument("--dataset",required=True)
    summarizer.add_argument("--run",type=Path,required=True)
    summarizer.add_argument("--output",type=Path,required=True)
    generator=commands.add_parser("generate",help="保留读音与来源生成 Rust 扰动数据")
    generator.add_argument("--config",type=Path,required=True)
    generator.add_argument("--dataset",required=True)
    generator.add_argument("--build-record",type=Path,required=True)
    generator.add_argument("--vocab",type=Path,required=True)
    generator.add_argument("--unigram",type=Path)
    generator.add_argument("--perturb",required=True)
    generator.add_argument("--neighbor-scheme",choices=("quanpin","xiaohe"),default="quanpin")
    generator.add_argument("--seed",type=int,default=20260930)
    generator.add_argument("--output",type=Path,required=True)
    return parser


def main(argv=None):
    args = _parser().parse_args(argv)
    try:
        if args.command == "build":
            record = build(args.repo, args.output)
            result = {"schema_version": 1, "build_record": str(record.path)}
        else:
            inputs = _inputs(args.config)
            if args.command == "validate":
                result = {"schema_version": 1, "status": "valid", "datasets": [d.id for d in inputs.datasets],
                          "input_files": len(inputs.hashes)}
            elif args.command=="summarize":
                from .runner import _resume
                directory=args.run.resolve()
                identity=load_json(directory/"provenance.json")
                _resume(directory,identity)
                if identity["inputs"].get(str(inputs.config_path))!=inputs.hashes[inputs.config_path]:
                    raise ValueError("summary configuration identity mismatch")
                dataset=next((d for d in inputs.datasets if d.id==args.dataset),None)
                if dataset is None or identity["run"]["dataset"]!=dataset.id:
                    raise ValueError("summary dataset mismatch")
                output=validate_output(inputs,args.output)
                if output==directory or output in directory.parents or directory in output.parents:
                    raise ValueError("summary output conflicts with run")
                if output.exists() and any(output.iterdir()):
                    raise ValueError("summary directory nonempty")
                _,rows=dataset_summary(dataset,load_json(directory/"report.json"),variant=identity["run"]["variant"])
                write_summary(output,rows)
                result={"schema_version":1,"status":"summarized","output":str(output)}
            else:
                source = load_json(args.build_record)
                record = load_build(args.build_record, Path(source["repo"]))
                if args.command=="generate":
                    generate(inputs,record,args.dataset,args.vocab,args.unigram,args.perturb,args.neighbor_scheme,args.seed,args.output)
                elif args.command=="scan":
                    scan(inputs,record,args.output,resume=args.resume)
                else:
                    config = RunConfig(args.dataset, args.scheme, inputs.config["learning_mode"],
                                       inputs.config["engine_tunes"], inputs.config.get("learner_config", {}), inputs.config["seed"])
                    run(config, inputs, record, args.output, resume=args.resume)
                result = {"schema_version": 1, "status": "success", "output": str(args.output.resolve())}
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except (ValueError, OSError, TypeError, KeyError, subprocess.SubprocessError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
