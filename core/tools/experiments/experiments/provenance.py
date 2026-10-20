"""干净源码的离线构建与记录复核；不接受旧 target 二进制入口。"""
# build 收据的 tool 是固定历史 schema 标识，不是模块入口；改目录不重写该标识。
from dataclasses import dataclass
import os
from pathlib import Path
import subprocess
from .json_io import fields, load_json, sha256, verify_hash, version, write_json
from .process import execute


@dataclass(frozen=True)
class BuildRecord:
    path: Path
    data: dict


def _capture(argv, repo):
    result = subprocess.run(argv, cwd=repo, capture_output=True, text=True, check=True)
    return result.stdout.strip()


def source_identity(repo):
    root = Path(_capture(["git", "rev-parse", "--show-toplevel"], repo)).resolve()
    workspace = repo.resolve()
    # 单仓库从 core/ 构建；历史独立检出仍可从其 Git 根复现。
    if workspace not in (root, root/"core"):
        raise ValueError("repo must be git root or its core workspace")
    status = _capture(["git", "status", "--porcelain", "--untracked-files=all"], root)
    if status:
        raise ValueError("dirty source: tracked changes or untracked files")
    lockfile = root / "Cargo.lock"
    return {"source_commit": _capture(["git", "rev-parse", "HEAD"], repo),
            "cargo_lock_sha256": sha256(lockfile)}


def _environment():
    # 记录 Cargo/Rust 与本地编译器配置，不收集令牌或其他无关环境变量。
    names = ("RUSTFLAGS", "CARGO_ENCODED_RUSTFLAGS", "RUSTC", "RUSTC_WRAPPER", "RUSTC_WORKSPACE_WRAPPER",
             "CARGO_BUILD_TARGET", "CARGO_TARGET_DIR", "CARGO_HOME", "RUSTUP_TOOLCHAIN", "CC", "CXX", "AR")
    return {name: os.environ.get(name) for name in names}


def build(repo, build_dir, *, executor=subprocess.run):
    repo, directory = Path(repo).resolve(), Path(build_dir).resolve()
    before = source_identity(repo)
    if directory == repo or directory in repo.parents:
        raise ValueError("build directory conflicts with source")
    if directory.exists() and (not directory.is_dir() or any(directory.iterdir())):
        raise ValueError("build directory nonempty")
    if repo in directory.parents:
        ignored = subprocess.run(["git", "check-ignore", "-q", str(directory/"target")], cwd=repo)
        if ignored.returncode:
            raise ValueError("build directory inside repo must be ignored")
    toolchain = {name: _capture([name, "--version"], repo) for name in ("rustc", "cargo")}
    directory.mkdir(parents=True, exist_ok=True)
    argv = ["cargo", "build", "--release", "--locked", "--offline", "-p", "cli", "-p", "lx-build",
            "--target-dir", str(directory/"target")]
    try:
        environment = _environment()
        execute(argv, repo, directory/"logs", executor)
        after = source_identity(repo)
        if after != before or _environment() != environment:
            raise ValueError("source or environment changed during build")
        binaries = {name: {"path": str(directory/"target"/"release"/name),
                           "sha256": sha256(directory/"target"/"release"/name)} for name in ("lingxi", "lx-build")}
        data = {"schema_version": 1, "tool": "lingxi_experiments.build", "repo": str(repo), **before,
                "argv": argv, "toolchain": toolchain, "environment": environment, "binaries": binaries}
        write_json(directory/"build.json", data)
        # 完成收据与记录同目录：手填 JSON 或任意 binary path 没有成功构建链。
        write_json(directory/"build-success.json", {"schema_version": 1, "build_sha256": sha256(directory/"build.json")})
        return BuildRecord(directory/"build.json", data)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        write_json(directory/"failure.json", {"schema_version": 1, "error": str(error)})
        raise


def load_build(path, repo):
    path = Path(path).resolve()
    record = BuildRecord(path, load_json(path))
    verify_build(record, Path(repo).resolve())
    return record


def verify_build(record, repo):
    repo = Path(repo).resolve()
    data = record.data
    fields(data, ("schema_version", "tool", "repo", "source_commit", "cargo_lock_sha256", "argv",
                  "toolchain", "environment", "binaries"))
    version(data)
    if data["tool"] != "lingxi_experiments.build" or Path(data["repo"]).resolve() != repo:
        raise ValueError("build source/tool mismatch")
    if record.path.name != "build.json" or load_json(record.path) != data:
        raise ValueError("build record mismatch")
    receipt = load_json(record.path.parent/"build-success.json")
    fields(receipt, ("schema_version", "build_sha256"))
    version(receipt)
    verify_hash(record.path, receipt["build_sha256"])
    identity = source_identity(repo)
    if any(identity[name] != data[name] for name in identity):
        raise ValueError("build source commit/lock mismatch; rebuild required")
    expected_argv = ["cargo", "build", "--release", "--locked", "--offline", "-p", "cli", "-p", "lx-build",
                     "--target-dir", str(record.path.parent/"target")]
    if data["argv"] != expected_argv:
        raise ValueError("build command mismatch")
    fields(data["binaries"], ("lingxi", "lx-build"))
    for name, item in data["binaries"].items():
        fields(item, ("path", "sha256"))
        binary = record.path.parent/"target"/"release"/name
        if Path(item["path"]).resolve() != binary.resolve():
            raise ValueError("binary must come from dedicated build target")
        verify_hash(binary, item["sha256"])
