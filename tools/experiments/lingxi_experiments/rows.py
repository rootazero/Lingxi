"""TSV 行身份与标注元数据；拼音编码只由 Rust 校验。"""
from .json_io import fields, load_json, version


def read_rows(path):
    rows = []
    for physical, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        columns = line.split("\t")
        if len(columns) not in (3, 4) or any(not c for c in columns[:3]):
            raise ValueError(f"invalid TSV row at {path}:{physical}")
        rows.append(dict(data_row=len(rows)+1, physical_line=physical,
                         sentence=columns[0], quanpin=columns[1], xiaohe=columns[2]))
    return rows


def annotations(dataset, rows):
    if dataset.readings is None:
        return {}
    source = load_json(dataset.readings)
    fields(source, ("schema_version", "rows"))
    version(source)
    if not isinstance(source["rows"], list):
        raise ValueError("readings rows must be a list")
    result = {}
    for item in source["rows"]:
        fields(item, ("data_row", "sentence", "syllables", "canonical_quanpin",
                      "canonical_xiaohe", "tags", "source"))
        index = item["data_row"]
        if type(index) is not int or not 1 <= index <= len(rows) or index in result:
            raise ValueError("duplicate or invalid annotation data_row")
        if item["sentence"] != rows[index-1]["sentence"]:
            raise ValueError("annotation sentence mismatch")
        for name in ("syllables", "tags"):
            if not isinstance(item[name], list) or any(not isinstance(s, str) or not s for s in item[name]):
                raise ValueError(f"invalid annotation {name}")
        if not item["syllables"] or item["source"] not in ("manual", "legacy-keys"):
            raise ValueError("invalid annotation source/syllables")
        for scheme in ("quanpin", "xiaohe"):
            key = item["canonical_"+scheme]
            if not isinstance(key, str) or not key:
                raise ValueError("invalid canonical keys")
            if dataset.input_kind == "canonical" and key != rows[index-1][scheme]:
                raise ValueError("canonical TSV differs from annotation")
        result[index] = item
    if len(result) != len(rows):
        raise ValueError("incomplete annotation coverage")
    return result


def subset_rows(dataset, rows, readings):
    result = {}
    for subset in dataset.subsets:
        fields(subset, ("id",), ("data_rows", "tags"))
        if not isinstance(subset["id"], str) or not subset["id"] or subset["id"] in result:
            raise ValueError("duplicate/invalid subset id")
        if ("data_rows" in subset) == ("tags" in subset):
            raise ValueError("subset requires either data_rows or tags")
        if "data_rows" in subset:
            ids = subset["data_rows"]
            if not isinstance(ids, list) or any(type(i) is not int or not 1 <= i <= len(rows) for i in ids):
                raise ValueError("invalid subset data_rows")
            if len(set(ids)) != len(ids):
                raise ValueError("duplicate subset data_rows")
        else:
            tags = subset["tags"]
            if not isinstance(tags, list) or not tags or any(not isinstance(t, str) or not t for t in tags):
                raise ValueError("invalid subset tags")
            if not readings:
                raise ValueError("tag subset requires readings")
            ids = [r["data_row"] for r in rows if set(tags).issubset(readings[r["data_row"]]["tags"])]
        result[subset["id"]] = ids
    return result
