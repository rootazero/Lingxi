"""严格 JSON、哈希和文件身份；拒绝重复键与非有限值。"""
import hashlib
import json
from pathlib import Path


def _pairs(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key}")
        result[key] = value
    return result


def _constant(value):
    raise ValueError(f"non-finite JSON number: {value}")


def load_json(path: Path):
    with Path(path).open(encoding="utf-8") as file:
        return json.load(file, object_pairs_hook=_pairs, parse_constant=_constant)


def fields(value, required, optional=()):
    if not isinstance(value, dict):
        raise ValueError("expected JSON object")
    missing = set(required) - value.keys()
    unknown = value.keys() - set(required) - set(optional)
    if missing or unknown:
        raise ValueError(f"missing fields {sorted(missing)}; unknown fields {sorted(unknown)}")


def version(value):
    if type(value.get("schema_version")) is not int or value["schema_version"] != 1:
        raise ValueError("unsupported schema_version; expected 1")


def sha256(path: Path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def verify_hash(path, expected):
    if not isinstance(expected, str) or len(expected) != 64 or sha256(path) != expected:
        raise ValueError(f"hash mismatch: {path}")


def write_json(path, value):
    path = Path(path)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n", encoding="utf-8")
