"""登记历史文件并可逆隔离；未知用途、引用证据和唯一副本保留。"""
import argparse
import json
import ctypes
from pathlib import Path
import os
import sys
from .json_io import load_json, sha256


def _path(repo, value):
    root = Path(repo).resolve()
    raw = Path(value)
    if ".." in raw.parts:
        raise ValueError("cleanup path contains parent traversal")
    path = raw if raw.is_absolute() else root / raw
    if not path.is_relative_to(root) or path == root:
        raise ValueError("cleanup path escapes repository")
    for parent in (path, *path.parents):
        if parent == root:
            break
        if parent.is_symlink():
            raise ValueError("cleanup path has symbolic link")
    return path


def _identity(path):
    if not path.is_file() or path.is_symlink() or path.stat().st_nlink != 1:
        raise ValueError("cleanup requires an ordinary unaliased file")
    return {"bytes": path.stat().st_size, "sha256": sha256(path)}


def _protected(path, protected):
    return any(path == item or path.is_relative_to(item) for item in protected)


def inventory_candidates(repo: Path, candidates: list[Path], protected: set[Path]) -> dict:
    root = Path(repo).resolve()
    protected = {Path(p).resolve() for p in protected}
    files = set()
    for candidate in candidates:
        path = _path(root, candidate)
        if path.is_dir():
            for child in path.rglob("*"):
                _path(root, child)
                if child.is_file():
                    files.add(child)
        elif path.exists():
            files.add(path)
        else:
            raise ValueError("cleanup candidate missing: " + str(path))
    items = []
    for path in sorted(files):
        identity = _identity(path)
        items.append({"path": str(path.relative_to(root)), **identity,
                      "protected": _protected(path, protected), "action": "keep",
                      "purpose": "unknown", "references": [], "rebuild": None,
                      "preserved_copy": None})
    return {"schema_version": 1, "items": items,
            "protected_paths": [str(p) for p in sorted(protected)],
            "kept_bytes": sum(i["bytes"] for i in items), "freed_bytes": 0}


def _checked_move(item, root, destination, protected):
    source = _path(root, item["path"])
    if item.get("protected") or _protected(source, protected):
        raise ValueError("protected evidence cannot be quarantined")
    if item.get("purpose") in (None, "", "unknown") or not item.get("rebuild"):
        raise ValueError("cleanup purpose and rebuild entry required")
    if not item.get("preserved_copy"):
        raise ValueError("verified preserved copy required")
    saved = _path(root, item["preserved_copy"])
    expected = {k: item[k] for k in ("bytes", "sha256")}
    if saved == source or _identity(source) != expected or _identity(saved) != expected:
        raise ValueError("cleanup identity or preserved copy mismatch")
    target = _path(root, destination / item["path"])
    if saved == target or target.exists() or target.is_symlink():
        raise ValueError("cleanup target already occupied")
    return {"source": str(source.relative_to(root)),
            "target": str(target.relative_to(root)), **expected}


def classify_candidates(manifest, repo, decisions):
    root = Path(repo).resolve()
    for item in manifest["items"]:
        path = Path(item["path"])
        keys = [k for k in decisions if path.is_relative_to(Path(k))]
        if not keys:
            continue
        key = max(keys, key=lambda k: len(Path(k).parts))
        decision = decisions[key]
        item["purpose"] = decision["purpose"]
        item["rebuild"] = decision.get("rebuild")
        prefix = decision.get("preserved_copy")
        if prefix:
            saved = _path(root, Path(prefix) / path.relative_to(Path(key)))
            if _identity(saved) != {k: item[k] for k in ("bytes", "sha256")}:
                raise ValueError("classified preserved copy mismatch")
            item["preserved_copy"] = str(saved.relative_to(root))
            if item["rebuild"] and not item["protected"]:
                item["action"] = "quarantine"
    manifest["kept_bytes"] = sum(i["bytes"] for i in manifest["items"] if i["action"] == "keep")
    return manifest


def _rename_noreplace(source, target):
    # 仅文件I/O：原子拒绝已存在目标，不能用exists()+可覆盖rename代替。
    if os.name == "nt":
        os.rename(source, target)
        return
    library = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin":
        function = library.renamex_np
        function.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
        arguments = (os.fsencode(source), os.fsencode(target), 0x00000004)  # SDK RENAME_EXCL
    elif sys.platform.startswith("linux") and hasattr(library, "renameat2"):
        function = library.renameat2
        function.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int,
                             ctypes.c_char_p, ctypes.c_uint)
        arguments = (-100, os.fsencode(source), -100, os.fsencode(target), 1)  # AT_FDCWD/NOREPLACE
    else:
        raise ValueError("atomic no-replace filesystem rename unavailable")
    function.restype = ctypes.c_int
    if function(*arguments) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), str(target))


def _move_batch(moves, root, reverse=False):
    completed = []
    try:
        for item in moves:
            source = _path(root, item["target" if reverse else "source"])
            target = _path(root, item["source" if reverse else "target"])
            if _identity(source) != {k: item[k] for k in ("bytes", "sha256")}:
                raise ValueError("move source identity changed")
            target.parent.mkdir(parents=True, exist_ok=True)
            _rename_noreplace(source, target)
            completed.append((source, target, item))
    except (OSError, ValueError):
        for source, target, item in reversed(completed):
            if _identity(target) != {k: item[k] for k in ("bytes", "sha256")}:
                raise ValueError("rollback identity changed; files retained for recovery")
            _rename_noreplace(target, source)
        raise


def quarantine_candidates(manifest: dict, repo: Path, destination: Path) -> dict:
    root = Path(repo).resolve()
    destination = _path(root, destination)
    protected = {Path(p).resolve() for p in manifest.get("protected_paths", [])}
    moves = []
    kept = 0
    seen = set()
    for item in manifest["items"]:
        if item["action"] == "keep":
            kept += item["bytes"]
            continue
        if item["action"] != "quarantine" or item["path"] in seen:
            raise ValueError("unknown or duplicate cleanup action")
        seen.add(item["path"])
        moves.append(_checked_move(item, root, destination, protected))
    sources = {m["source"] for m in moves}
    for item in manifest["items"]:
        saved = _path(root, item["preserved_copy"]) if item.get("preserved_copy") else None
        if item["action"] == "quarantine" and str(saved.relative_to(root)) in sources:
            raise ValueError("preserved copy cannot itself be moved")
    _move_batch(moves, root)
    return {"schema_version": 1, "moves": moves,
            "quarantined_bytes": sum(m["bytes"] for m in moves),
            "kept_bytes": kept, "freed_bytes": 0}


def restore_candidates(log: dict, repo: Path) -> None:
    root = Path(repo).resolve()
    for item in log["moves"]:
        target = _path(root, item["source"])
        current = _path(root, item["target"])
        if target.exists() or target.is_symlink():
            raise ValueError("restore refuses occupied original path")
        if _identity(current) != {k: item[k] for k in ("bytes", "sha256")}:
            raise ValueError("restore identity mismatch")
    _move_batch(log["moves"], root, reverse=True)


def _parser():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    for name, options in (("inventory", ("candidates", "protected", "output")),
                          ("quarantine", ("manifest", "destination", "log")),
                          ("restore", ("log",))):
        command = sub.add_parser(name)
        command.add_argument("--repo", type=Path, required=True)
        for option in options:
            command.add_argument("--" + option, type=Path, required=True)
        if name == "inventory":
            command.add_argument("--decisions", type=Path)
    return parser


def _new_output(repo, output):
    path = _path(repo, output)
    if path.exists() or path.is_symlink():
        raise ValueError("cleanup output already exists")
    path.parent.mkdir(parents=True, exist_ok=True)
    return path


def _write_new(path, value):
    with path.open("x") as stream:
        json.dump(value, stream, ensure_ascii=False, sort_keys=True, indent=2)
        stream.write("\n")


def main(argv=None):
    args = _parser().parse_args(argv)
    try:
        if args.command == "inventory":
            output = _new_output(args.repo, args.output)
            value = inventory_candidates(args.repo, [Path(p) for p in load_json(args.candidates)],
                                         {Path(p) for p in load_json(args.protected)})
            if args.decisions:
                classify_candidates(value, args.repo, load_json(args.decisions))
            _write_new(output, value)
            print("inventoried:", len(value["items"]), "bytes:", value["kept_bytes"])
        elif args.command == "quarantine":
            output = _new_output(args.repo, args.log)
            value = quarantine_candidates(load_json(args.manifest), args.repo, args.destination)
            try:
                _write_new(output, value)
            except OSError:
                restore_candidates(value, args.repo)
                raise
            print("quarantined:", value["quarantined_bytes"], "freed:", value["freed_bytes"])
        else:
            restore_candidates(load_json(args.log), args.repo)
            print("restored")
        return 0
    except (OSError, ValueError, KeyError) as error:
        print("cleanup error:", error)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
