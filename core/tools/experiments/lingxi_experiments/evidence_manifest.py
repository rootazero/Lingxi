"""公开元数据清单的路径转换；语料和读音文件保持原字节。"""
from copy import deepcopy
from pathlib import Path
from .evidence_paths import map_path
from .json_io import load_json


def declared_path(value, base, roots, mappings):
    if Path(value).is_absolute():
        return map_path(value, mappings, tuple(roots.values()))
    path = (base / value).resolve()
    if not any(path.is_relative_to(Path(root).resolve()) for root in roots.values()):
        raise ValueError("manifest relative path outside registered roots")
    return path


def local_symbol(path, roots):
    for name, root in sorted(roots.items(), key=lambda item: len(str(item[1])), reverse=True):
        root = Path(root).resolve()
        if path.is_relative_to(root):
            suffix = path.relative_to(root).as_posix()
            return "${" + name + "}" + ("/" + suffix if suffix != "." else "")
    raise ValueError("manifest path lacks registered symbol root")


def manifest_config(data, config_path, inputs, roots, mappings):
    if not data.get("manifest"):
        return None
    path = declared_path(data["manifest"], config_path.parent, roots, mappings)
    original = next((item for item in inputs if
        (Path(roots[item["root"]]) / item["path"]).resolve() == path), None)
    if original is None:
        raise ValueError("manifest absent from original input identity")
    value = deepcopy(load_json(path))
    for dataset in value["datasets"]:
        for name in ("path", "readings", "generation_record"):
            if dataset.get(name) is not None:
                resolved = declared_path(dataset[name], path.parent, roots, mappings)
                dataset[name] = local_symbol(resolved, roots)
    return {"original": original, "value": value}


def config_paths(value, original, config_path, roots, mappings):
    for field in ("dict", "learner"):
        if original.get(field, {}).get("path") is not None:
            path = declared_path(original[field]["path"], config_path.parent, roots, mappings)
            value[field]["path"] = local_symbol(path, roots)
    for dataset, source in zip(value.get("external_datasets", []),
                               original.get("external_datasets", [])):
        for field in ("path", "readings", "generation_record"):
            if source.get(field) is not None:
                path = declared_path(source[field], config_path.parent, roots, mappings)
                dataset[field] = local_symbol(path, roots)
    return value
