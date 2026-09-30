"""固定文本分组分区；不能按实验结果改种子。"""
import hashlib
from .models import Partition

RECIPE = {"version": 1, "seed": 20260930, "algorithm": "sha256-first8-big-endian-mod5", "development_remainder": 0}


def partition_rows(rows):
    development, acceptance = [], []
    for row in rows:
        digest = hashlib.sha256(("20260930\n"+row["sentence"]).encode("utf-8")).digest()
        target = development if int.from_bytes(digest[:8], "big") % 5 == 0 else acceptance
        target.append(row)
    return Partition(development, acceptance)
