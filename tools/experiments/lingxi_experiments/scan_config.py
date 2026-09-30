"""网格配置与开发集入口校验。"""
from .json_io import fields
from .grid import GRIDS


def validate_grid(value, source):
    fields(value,("kind",),("axis","axes","target_subset","training_dataset","cross_domain_datasets"))
    if source["purpose"] != "scan":
        raise ValueError("grid requires scan purpose")
    if value["kind"] == "spelling":
        if ("axis" in value) == ("axes" in value):
            raise ValueError("spelling requires axis or axes")
        axes = value.get("axes",[value.get("axis")])
        if not isinstance(axes,list) or not axes or any(a not in GRIDS or not a.endswith("_penalty") for a in axes):
            raise ValueError("unknown spelling axes")
        if len(set(axes)) != len(axes) or "training_dataset" in value or "cross_domain_datasets" in value:
            raise ValueError("invalid spelling grid fields")
        if "target_subset" in value and (len(axes)!=1 or not isinstance(value["target_subset"],str)):
            raise ValueError("target_subset requires a single axis")
    elif value["kind"] == "learning":
        if any(n in value for n in ("axis","axes","target_subset")) or source["learning_mode"]!="learn":
            raise ValueError("learning grid requires learn protocol")
        cross = value.get("cross_domain_datasets")
        training = value.get("training_dataset")
        if not isinstance(training,str) or training not in source["datasets"]:
            raise ValueError("learning grid requires training_dataset")
        if not isinstance(cross,list) or not cross or any(not isinstance(n,str) or n not in source["datasets"] or n==training for n in cross):
            raise ValueError("learning grid requires independent cross_domain_datasets")
        if len(set(cross))!=len(cross) or set(source["datasets"])!={training,*cross}:
            raise ValueError("learning dataset coverage mismatch")
    else:
        raise ValueError("unknown grid kind")
    return value
