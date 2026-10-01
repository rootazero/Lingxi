"""历史目录迁移与公开符号根；不修改原始路径记录。"""
from pathlib import Path, PurePosixPath


def _suffix(value, prefix):
    path, root = PurePosixPath(value), PurePosixPath(prefix)
    if ".." in path.parts or ".." in root.parts:
        raise ValueError("parent traversal in evidence path")
    try:
        return path.relative_to(root)
    except ValueError:
        return None


def _match(value, mappings):
    for prefix in sorted(mappings, key=lambda x: len(PurePosixPath(x).parts), reverse=True):
        suffix = _suffix(value, prefix)
        if suffix is not None:
            return prefix, suffix
    raise ValueError(f"unknown evidence root: {value}")


def map_path(value: str, mappings: dict[str, Path], allowed_roots: tuple[Path, ...]) -> Path:
    prefix, suffix = _match(value, mappings)
    result = (Path(mappings[prefix]) / suffix).resolve()
    if not any(result.is_relative_to(Path(root).resolve()) for root in allowed_roots):
        raise ValueError(f"evidence path outside allowed roots: {value}")
    return result


def public_argument(value: str, symbols: dict[str, str]) -> str:
    head, separator, tail = value.partition("=")
    path = tail if separator and tail.startswith("/") else value
    if not path.startswith("/"):
        return value
    prefix, suffix = _match(path, symbols)
    rendered = symbols[prefix] + ("/" + str(suffix) if str(suffix) != "." else "")
    return head + separator + rendered if path == tail else rendered
