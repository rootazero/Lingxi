"""历史索引输出保护；原证据和输入文件保持原字节。"""
import json
import os
from pathlib import Path
import tempfile
from .evidence_verify import references, local_reference


def protected_paths(index, roots, extra=()):
    result = {Path(p).resolve() for p in extra}
    for item in references(index):
        if item.get("availability") != "published" and item["root"] in roots:
            result.add(local_reference(item, roots))
    return result


def guard_output(path, protected, forbidden_roots=()):
    path = Path(path)
    resolved = path.resolve()
    if any(resolved.is_relative_to(Path(root).resolve()) for root in forbidden_roots):
        raise ValueError("output conflicts with historical archive")
    if resolved in protected:
        raise ValueError("output conflicts with evidence/input")
    if path.is_symlink() or (path.exists() and path.stat().st_nlink != 1):
        raise ValueError("output has file alias")
    if path.exists():
        identity = (path.stat().st_dev, path.stat().st_ino)
        if any(p.exists() and (p.stat().st_dev, p.stat().st_ino) == identity for p in protected):
            raise ValueError("output aliases evidence/input")


def write_report(path, value, protected, forbidden_roots=()):
    guard_output(path, protected, forbidden_roots)
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        json.dump(value, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    try:
        guard_output(path, protected, forbidden_roots)
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()
