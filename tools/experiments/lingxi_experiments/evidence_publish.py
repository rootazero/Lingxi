"""确定性公开表示；新本地配置不覆盖已有证据。"""
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import tempfile
from .evidence_models import validate_index
from .evidence_output import guard_output, protected_paths
from .evidence_verify import verify_index


def encoded(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2) + "\n").encode()


def _manifest_bytes(value):
    content = encoded(value)
    if len(content.splitlines()) > 800:
        return (json.dumps(value, ensure_ascii=False, sort_keys=True) + "\n").encode()
    return content


def _descriptor(path, content):
    return {"root": "INDEX", "path": path, "sha256": hashlib.sha256(content).hexdigest(),
            "availability": "published"}


def _package(index, name):
    index = deepcopy(index)
    files = {}
    for group in index["groups"]:
        config = group["config"]
        if config and config.get("value") is not None:
            manifest = config.get("manifest")
            if manifest:
                content = _manifest_bytes(manifest["value"])
                public_hash = hashlib.sha256(content).hexdigest()
                mp = (f"manifests/{index['batch']}/{manifest['original']['sha256']}"
                      f"-{public_hash}.json")
                files[mp] = content
                manifest["public"] = _descriptor(mp, content)
                config["value"]["manifest"] = "${INDEX}/" + mp
                # 元数据清单独立保存，避免每个子运行重复嵌入所有来源行号。
                del manifest["value"]
            slug = re.sub(r"[^a-zA-Z0-9_.-]", "_", group["group_id"])
            path = f"configs/{index['batch']}/{slug}.json"
            if path in files:
                raise ValueError("public config filename collision")
            files[path] = encoded(config["value"])
            config["public"] = _descriptor(path, files[path])
        for command in group["commands"]:
            command["public_sha256"] = hashlib.sha256(encoded(command["public"])).hexdigest()
    validate_index(index)
    # 明细由机器消费；紧凑 JSON 避免一个归档生成数十万格式化行。
    files[name] = (json.dumps(index, ensure_ascii=False, sort_keys=True) + "\n").encode()
    files.update(_markdown_package(index, name))
    return files


def _markdown_package(index, name):
    stem = Path(name).stem
    result = {}
    head = deepcopy(index)
    head["groups"] = []
    navigation = [markdown(head), "## 逐组配置与完整命令", ""]
    groups = sorted(index["groups"], key=lambda g: (not g.get("final", False),
                                                    g["status"] != "success", g["group_id"]))
    for offset in range(0, len(groups), 20):
        chunk = groups[offset:offset + 20]
        path = f"{stem}-groups/{offset // 20 + 1:03}.md"
        head["groups"] = chunk
        result[path] = markdown(head).encode()
        navigation.append(f"- [{chunk[0]['group_id']} → {chunk[-1]['group_id']}]({path})")
    result[Path(name).with_suffix('.md').name] = ("\n".join(navigation) + "\n").encode()
    return result


def markdown(index):
    rows = [f"# {index['batch'].upper()} 批公开证据索引", "",
            "原始文件在本地归档中；本页命令仅替换机器相关根，不修改原收据。",
            "完整 JSON 保存输入、结果、源码、二进制和原/公开表示各自的 SHA。", "",
            "复跑：检出组内源码提交，按 roots 设置本地映射；materialize 生成新配置，",
            "使用新 build 收据和新 run 输出。归档命令用于历史核对，不能直接复用旧成功目录。", "",
            "符号根：" + json.dumps(index["roots"], ensure_ascii=False), "",
            "覆盖：" + json.dumps(index["coverage"], ensure_ascii=False), ""]
    for group in index["groups"]:
        rows.extend([f"## {group['group_id']}", "", f"状态：{group['status']}；方案：{group['scheme']}。", ""])
        config = group["config"] or {}
        for key in ("original", "public"):
            item = config.get(key)
            if item:
                rows.append(f"{key} 配置：`{item['root']}/{item['path']}`；SHA `{item['sha256']}`。\n")
        for command in group["commands"]:
            public = command["public"]
            rows.extend([f"工作目录：`{public.get('cwd', 'see script')}`", "", "```sh",
                         shlex.join(public["argv"]), "```", ""])
        if not group["commands"]:
            rows.append("无独立 command.json；调用来源见组内脚本/矩阵证据。\n")
    return "\n".join(rows)


def _commit_files(files, destination):
    destination.mkdir(parents=True, exist_ok=True)
    before = {}
    with tempfile.TemporaryDirectory(dir=destination) as tmp:
        stage = Path(tmp)
        for relative, content in files.items():
            path = destination / relative
            if not path.resolve().is_relative_to(destination.resolve()):
                raise ValueError("published output parent escapes destination")
            if path.is_symlink() or (path.exists() and path.stat().st_nlink != 1):
                raise ValueError("published output has link alias")
            before[relative] = path.read_bytes() if path.exists() else None
            staged = stage / relative
            staged.parent.mkdir(parents=True, exist_ok=True)
            staged.write_bytes(content)
        replaced = []
        try:
            for relative in files:
                path = destination / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                os.replace(stage / relative, path)
                replaced.append(relative)
        except OSError:
            for relative in reversed(replaced):
                path = destination / relative
                if before[relative] is None:
                    path.unlink()
                else:
                    path.write_bytes(before[relative])
            raise


def publish_index(index: dict, output: Path, *, roots: dict) -> None:
    validate_index(index)
    output = Path(output)
    files = _package(index, output.name)
    protected = protected_paths(index, roots)
    for relative in files:
        guard_output(output.parent / relative, protected, (roots["ARCHIVE"],))
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp)
        for relative, content in files.items():
            path = stage / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content)
        candidate = json.loads(files[output.name])
        result = verify_index(candidate, {**roots, "INDEX": stage}, scope="full")
        if not result["ok"]:
            raise ValueError("candidate evidence/coverage verification failed")
    _commit_files(files, output.parent)


def _materialized(value, roots):
    if isinstance(value, dict):
        return {k: _materialized(v, roots) for k, v in value.items()}
    if isinstance(value, list):
        return [_materialized(v, roots) for v in value]
    if not isinstance(value, str):
        return value
    def replace(match):
        if match[1] not in roots:
            raise ValueError("unknown materialization root: " + match[1])
        return str(Path(roots[match[1]]).resolve())
    return re.sub(r"\$\{([^}]+)\}", replace, value)


def materialize_config(config: dict, roots: dict, output: Path) -> Path:
    value = _materialized(config, roots)
    output = Path(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists() or output.is_symlink():
        raise ValueError("materialized config target already exists")
    manifest = None
    if value.get("manifest"):
        source = Path(value["manifest"])
        manifest = output.with_suffix('.manifest.json')
        if manifest.exists() or manifest.is_symlink():
            raise ValueError("materialized manifest target already exists")
        data = _materialized(json.loads(source.read_text()), roots)
        with manifest.open("xb") as stream:
            stream.write(encoded(data))
        value["manifest"] = str(manifest.resolve())
    try:
        with output.open("xb") as stream:
            stream.write(encoded(value))
    except OSError:
        if manifest:
            manifest.unlink()
        raise
    return output
