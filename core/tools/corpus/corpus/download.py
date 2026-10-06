"""下载：HF 数据集文件按 revision，git 仓库浅取指定 commit。已存在且版本一致则跳过。"""

from __future__ import annotations

import subprocess
from pathlib import Path

from huggingface_hub import hf_hub_download

from .sources import Source

STAMP = ".lingxi-revision"


def download_all(sources: list[Source], raw_dir: Path) -> None:
    for source in sources:
        target = Path(raw_dir) / source.name
        if source.kind == "hf":
            _download_hf(source, target)
        else:
            _fetch_git(source, target)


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


def _git(cwd: Path, *args: str) -> None:
    subprocess.run(["git", "-C", str(cwd), *args], check=True)
