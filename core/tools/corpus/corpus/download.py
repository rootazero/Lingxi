"""下载：HF 数据集文件按 revision，git 仓库浅取指定 commit，raw 按文件列表下载。
已存在且版本一致则跳过。"""

from __future__ import annotations

import hashlib
import subprocess
import urllib.request
from pathlib import Path

from huggingface_hub import hf_hub_download

from .sources import Source

STAMP = ".lingxi-revision"
MANIFEST = "SHA256SUMS"


def download_all(sources: list[Source], raw_dir: Path) -> None:
    for source in sources:
        target = Path(raw_dir) / source.name
        if source.kind == "hf":
            _download_hf(source, target)
        elif source.kind == "git":
            _fetch_git(source, target)
        else:
            _download_raw(source, target)


def _download_hf(source: Source, target: Path) -> None:
    target.mkdir(parents=True, exist_ok=True)
    for filename in source.files:
        if (target / filename).exists():
            print(f"{source.name}: {filename} exists, skip")
            continue
        print(f"{source.name}: downloading {filename} @ {source.revision[:12]}")
        hf_hub_download(
            repo_id=source.repo_or_url,
            filename=filename,
            repo_type="dataset",
            revision=source.revision,
            local_dir=target,
        )


def _fetch_git(source: Source, target: Path) -> None:
    stamp = target / STAMP
    if stamp.exists() and stamp.read_text().strip() == source.revision:
        print(f"{source.name}: at {source.revision[:12]}, skip")
        return
    target.mkdir(parents=True, exist_ok=True)
    if not (target / ".git").exists():
        _git(target, "init", "-q")
    print(f"{source.name}: fetching {source.revision[:12]}")
    _git(target, "fetch", "-q", "--depth", "1", source.repo_or_url, source.revision)
    _git(target, "checkout", "-q", "--force", "FETCH_HEAD")
    stamp.write_text(source.revision + "\n")


def _download_raw(source: Source, target: Path) -> None:
    """按 url + 文件名下载纯文本文件；已存在且校验一致则跳过。"""
    target.mkdir(parents=True, exist_ok=True)
    identity = raw_identity(source)
    if _raw_is_current(source, target, identity):
        print(f"{source.name}: up to date, skip")
        _write_manifest(target, source.files)
        return
    for filename in source.files:
        url = source.repo_or_url.rstrip("/") + "/" + filename
        print(f"{source.name}: downloading {filename}")
        fetch_file(url, target / filename)
    _verify(target, source)
    _write_manifest(target, source.files)
    (target / STAMP).write_text(identity + "\n")


def fetch_file(url: str, dest: Path) -> None:
    """下载单个 URL 到 dest。"""
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with urllib.request.urlopen(url, timeout=60) as response:
        dest.write_bytes(response.read())


def file_sha256(path: Path) -> str:
    """计算文件的 sha256 摘要（十六进制）。"""
    digest = hashlib.sha256()
    with Path(path).open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def raw_identity(source: Source) -> str:
    """raw 来源的身份指纹：url、文件清单与登记的 sha256 摘要。"""
    parts = [source.repo_or_url, *source.files]
    parts.extend(f"{name}:{digest}" for name, digest in source.sha256)
    return hashlib.sha256("\n".join(parts).encode("utf-8")).hexdigest()


def _raw_is_current(source: Source, target: Path, identity: str) -> bool:
    """文件齐全、摘要一致且指纹没变时才算已是最新。"""
    stamp = target / STAMP
    if not stamp.exists() or stamp.read_text().strip() != identity:
        return False
    for filename in source.files:
        if not (target / filename).exists():
            return False
    for filename, digest in source.sha256:
        path = target / filename
        if not path.exists() or file_sha256(path) != digest:
            return False
    return True


def _verify(target: Path, source: Source) -> None:
    """校验登记了 sha256 的文件；不匹配直接报错。"""
    for filename, digest in source.sha256:
        path = target / filename
        if not path.exists():
            raise FileNotFoundError(f"{path}: missing, cannot verify sha256")
        actual = file_sha256(path)
        if actual != digest:
            raise ValueError(
                f"{path}: sha256 mismatch: expected {digest}, got {actual}"
            )


def _write_manifest(target: Path, files: tuple[str, ...]) -> None:
    """写出 SHA256SUMS 清单（sha256sum 格式）。"""
    lines = []
    for filename in files:
        path = target / filename
        if path.exists():
            lines.append(f"{file_sha256(path)}  {filename}")
    (target / MANIFEST).write_text("\n".join(lines) + "\n", encoding="utf-8")


def _git(cwd: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(cwd), *args], check=True)
