"""公开历史索引版本与结构校验。"""
import re


GROUP_FIELDS = ("group_id", "kind", "status", "scheme", "parent_group_id", "config",
                "commands", "build", "inputs", "outputs", "report_refs", "reproduction")
STATUSES = {"success", "failure", "superseded", "missing_evidence"}


def _hashes(value):
    if isinstance(value, dict):
        for name, child in value.items():
            if name.endswith("sha256") and child is not None:
                if not isinstance(child, str) or not re.fullmatch("[0-9a-f]{64}", child):
                    raise ValueError(f"invalid SHA256 field: {name}")
            _hashes(child)
    elif isinstance(value, list):
        for child in value:
            _hashes(child)


def _group(group):
    if not isinstance(group, dict) or set(GROUP_FIELDS) - group.keys():
        raise ValueError("missing group fields")
    if not isinstance(group["group_id"], str) or not group["group_id"]:
        raise ValueError("empty group id")
    if group["status"] not in STATUSES:
        raise ValueError("invalid group status")
    reasons = group.get("not_applicable", {})
    for name in GROUP_FIELDS:
        if group[name] is None and not reasons.get(name):
            raise ValueError(f"null field requires reason: {name}")
    for name in ("commands", "inputs", "outputs", "report_refs"):
        if not isinstance(group[name], list):
            raise ValueError(f"expected list: {name}")
    _hashes(group)


def validate_index(index: dict) -> None:
    required = {"schema_version", "batch", "generated_from", "roots", "groups", "coverage"}
    if not isinstance(index, dict) or required - index.keys():
        raise ValueError("missing index fields")
    if type(index["schema_version"]) is not int or index["schema_version"] != 1:
        raise ValueError("unsupported index version")
    if index["batch"] not in ("d", "e") or not isinstance(index["groups"], list):
        raise ValueError("invalid index batch/groups")
    seen = set()
    for group in index["groups"]:
        _group(group)
        if group["group_id"] in seen:
            raise ValueError("duplicate group id")
        seen.add(group["group_id"])
    if any(g["parent_group_id"] not in seen for g in index["groups"]
           if g["parent_group_id"] is not None):
        raise ValueError("unknown parent group")
