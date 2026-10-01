"""按已登记的文件和文本身份保护数据角色，别名不能解除冻结。"""
from .json_io import verify_hash
from .rows import read_rows


def validate_role_identity(dataset, datasets, hashes):
    texts = None
    for known in datasets.values():
        if known.id == dataset.id or known.role == dataset.role:
            continue
        fixed_partition = (dataset.partition in ("development", "acceptance")
                           and dataset.parent == known.id and known.role == "historical")
        if not fixed_partition and (dataset.path == known.path or dataset.sha256 == known.sha256):
            raise ValueError("dataset alias must inherit known role")
        if dataset.role == "development" and known.role == "acceptance":
            verify_hash(known.path, known.sha256)
            hashes[known.path] = known.sha256
            if texts is None:
                texts = {r["sentence"] for r in read_rows(dataset.path)}
            if texts & {r["sentence"] for r in read_rows(known.path)}:
                raise ValueError("development text overlaps frozen acceptance data")
