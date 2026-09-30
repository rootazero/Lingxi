"""版本化清单、输入哈希及派生角色验证。"""
from pathlib import Path
from .json_io import fields, load_json, version, verify_hash, sha256
from .models import Dataset, Manifest, ValidatedInputs
from .partition import RECIPE, partition_rows
from .rows import read_rows, annotations, subset_rows
from .tuning import validate_tunes, validate_learner
from .roles import validate_role_identity

SCHEMES = {"quanpin", "xiaohe"}
ROLES = {"development", "acceptance", "historical"}
REQUIRED = ("id", "path", "sha256", "readings", "readings_sha256", "role",
            "input_kind", "applicable_schemes", "subsets")
OPTIONAL = ("parent", "partition", "partition_recipe", "source_data_rows",
            "generation_record", "generation_record_sha256", "exclude_acceptance_overlap")


def local_path(base, value):
    if not isinstance(value, str) or not value:
        raise ValueError("expected nonempty path")
    return (base / value).resolve()


def scheme_list(value):
    if not isinstance(value, list) or not value or any(s not in SCHEMES for s in value if isinstance(s, str)):
        raise ValueError("invalid schemes")
    if any(not isinstance(s, str) for s in value) or len(set(value)) != len(value):
        raise ValueError("invalid/duplicate schemes")
    return tuple(value)


def dataset_from_json(value, base):
    fields(value, REQUIRED, OPTIONAL)
    if not isinstance(value["id"], str) or not value["id"]:
        raise ValueError("invalid dataset id")
    if value["role"] not in ROLES or value["input_kind"] not in ("canonical", "typed"):
        raise ValueError("unknown dataset role/input_kind")
    if not isinstance(value["subsets"], list):
        raise ValueError("subsets must be a list")
    def optional_path(name):
        return None if value.get(name) is None else local_path(base, value[name])
    return Dataset(value["id"], local_path(base, value["path"]), value["sha256"],
                   optional_path("readings"), value["readings_sha256"], value["role"],
                   value["input_kind"], scheme_list(value["applicable_schemes"]), tuple(value["subsets"]),
                   value.get("parent"), value.get("partition"), value.get("partition_recipe"),
                   tuple(value.get("source_data_rows", [])), optional_path("generation_record"),
                   value.get("generation_record_sha256"), value.get("exclude_acceptance_overlap",False))


def load_manifest(path):
    path = Path(path).resolve()
    source = load_json(path)
    fields(source, ("schema_version", "datasets"))
    version(source)
    if not isinstance(source["datasets"], list):
        raise ValueError("datasets must be a list")
    datasets = {}
    for value in source["datasets"]:
        dataset = dataset_from_json(value, path.parent)
        if dataset.id in datasets:
            raise ValueError("duplicate dataset id")
        datasets[dataset.id] = dataset
    return Manifest(path, datasets)


def _track(hashes, path, expected):
    if path is None:
        if expected is not None:
            raise ValueError("hash specified without a path")
        return
    verify_hash(path, expected)
    if path in hashes and hashes[path] != expected:
        raise ValueError("conflicting hashes for same path")
    hashes[path] = expected


def _dataset_checks(dataset, hashes):
    _track(hashes, dataset.path, dataset.sha256)
    _track(hashes, dataset.readings, dataset.readings_sha256)
    _track(hashes, dataset.generation_record, dataset.generation_record_sha256)
    rows = read_rows(dataset.path)
    readings = annotations(dataset, rows)
    subset_rows(dataset, rows, readings)
    return rows


def _lineage(dataset, datasets, hashes, stack=()):
    if dataset.id in stack:
        raise ValueError("cyclic dataset parent")
    rows = _dataset_checks(dataset, hashes)
    if type(dataset.exclude_acceptance_overlap) is not bool:
        raise ValueError("exclude_acceptance_overlap must be boolean")
    if dataset.parent is None:
        if dataset.partition is not None or dataset.source_data_rows or dataset.partition_recipe is not None or dataset.exclude_acceptance_overlap:
            raise ValueError("partition metadata requires parent")
        return rows
    if not isinstance(dataset.parent, str) or dataset.parent not in datasets:
        raise ValueError("unknown dataset parent")
    parent = datasets[dataset.parent]
    parent_rows = _lineage(parent, datasets, hashes, (*stack, dataset.id))
    if dataset.partition is not None:
        if parent.role != "historical" or parent.parent is not None or dataset.partition not in ("development", "acceptance"):
            raise ValueError("role change requires fixed external historical partition")
        if dataset.role != dataset.partition or dataset.partition_recipe != RECIPE:
            raise ValueError("invalid partition role/recipe")
        selected = getattr(partition_rows(parent_rows), dataset.partition)
    else:
        if dataset.role != parent.role:
            raise ValueError("derived dataset must inherit parent role; acceptance cannot be development")
        selected = parent_rows
    if dataset.exclude_acceptance_overlap:
        selected = _eligible_rows(dataset,selected,datasets,hashes)
    ids = dataset.source_data_rows or tuple(r["data_row"] for r in selected)
    if tuple(ids) != tuple(r["data_row"] for r in selected):
        raise ValueError("source_data_rows differ from fixed partition")
    if [r["sentence"] for r in rows] != [r["sentence"] for r in selected]:
        raise ValueError("derived sentence identity mismatch")
    if dataset.generation_record:
        record = load_json(dataset.generation_record)
        version(record)
        if record.get("recipe_version") != 1 or record.get("input_sha256") != parent.sha256:
            raise ValueError("generation record parent/recipe mismatch")
        generated = [r for r in record.get("rows", []) if not r.get("dropped")]
        if len(generated) != len(rows):
            raise ValueError("generation record row coverage mismatch")
        for row, generated_row in zip(rows, generated):
            if any(row[s] != generated_row.get("typed_"+s) for s in SCHEMES):
                raise ValueError("generated TSV keys differ from record")
    return rows


def _eligible_rows(dataset, rows, datasets, hashes):
    if dataset.partition is not None or dataset.role != "development" or dataset.input_kind != "canonical":
        raise ValueError("acceptance exclusion requires canonical development derivative")
    excluded = set()
    for known in datasets.values():
        if known.role == "acceptance":
            _track(hashes,known.path,known.sha256)
            excluded.update(r['sentence'] for r in read_rows(known.path))
    return [r for r in rows if r['sentence'] not in excluded]


def _config(path):
    source = load_json(path)
    fields(source, ("schema_version", "recipe_version", "manifest", "dict", "datasets", "schemes",
                    "purpose", "learning_mode", "engine_tunes", "seed"),
           ("learner_config", "learner", "external_datasets", "grid"))
    version(source)
    if type(source["recipe_version"]) is not int or source["recipe_version"] != 1:
        raise ValueError("unsupported recipe_version")
    if source["purpose"] not in ("scan", "acceptance", "diagnostic", "historical"):
        raise ValueError("unknown purpose")
    if source["learning_mode"] not in ("cold", "learn", "learner"):
        raise ValueError("unknown learning_mode")
    if type(source["seed"]) is not int or not 0 <= source["seed"] <= 2**64-1:
        raise ValueError("invalid seed")
    scheme_list(source["schemes"])
    validate_tunes(source["engine_tunes"])
    validate_learner(source.get("learner_config", {}))
    if source["learning_mode"] == "cold" and ("learner_config" in source or "learner" in source):
        raise ValueError("learner settings require learning_mode learn/learner")
    if (source["learning_mode"] == "learner") != ("learner" in source):
        raise ValueError("learner source is required only for learner mode")
    if not isinstance(source["datasets"], list) or not source["datasets"] or any(not isinstance(s, str) for s in source["datasets"]):
        raise ValueError("datasets must be a nonempty id list")
    if len(set(source["datasets"])) != len(source["datasets"]):
        raise ValueError("duplicate dataset request")
    if "grid" in source:
        from .scan_config import validate_grid
        validate_grid(source["grid"],source)
    return source


def validate_inputs(manifest, config_path):
    path = Path(config_path).resolve()
    source = _config(path)
    if local_path(path.parent, source["manifest"]) != manifest.path:
        raise ValueError("config manifest path mismatch")
    datasets = dict(manifest.datasets)
    external = source.get("external_datasets", [])
    if not isinstance(external, list):
        raise ValueError("external_datasets must be a list")
    for value in external:
        dataset = dataset_from_json(value, path.parent)
        if dataset.id in datasets:
            raise ValueError("duplicate external dataset id")
        datasets[dataset.id] = dataset
    hashes = {path: sha256(path), manifest.path: sha256(manifest.path)}
    fields(source["dict"], ("path", "sha256"))
    dictionary = local_path(path.parent, source["dict"]["path"])
    _track(hashes, dictionary, source["dict"]["sha256"])
    requested = []
    for name in source["datasets"]:
        if name not in datasets:
            raise ValueError(f"unknown dataset {name}")
        dataset = datasets[name]
        _lineage(dataset, datasets, hashes)
        validate_role_identity(dataset, datasets, hashes)
        if source["purpose"] == "scan" and dataset.role != "development":
            raise ValueError(f"scan prohibits {dataset.role} dataset {name}")
        if source["purpose"] == "acceptance" and dataset.role != "acceptance":
            raise ValueError("acceptance requires frozen acceptance role")
        explicit_scan=source['purpose']=='scan' and 'target_datasets' in source.get('grid',{})
        applicable=(bool(set(source['schemes']) & set(dataset.applicable_schemes)) if explicit_scan
                    else set(source["schemes"]).issubset(dataset.applicable_schemes))
        if not applicable:
            raise ValueError("scheme not applicable to dataset")
        if source["learning_mode"] != "cold" and dataset.input_kind == "typed" and dataset.readings is None:
            raise ValueError("typed learning experiment requires canonical readings")
        requested.append(dataset)
    learner = _learner(source, path.parent, hashes)
    return ValidatedInputs(Manifest(manifest.path, datasets), path, source, dictionary, tuple(requested), hashes, learner)


def _learner(config, base, hashes):
    if "learner" not in config:
        return None
    item = config["learner"]
    fields(item, ("path", "hashes"))
    directory = local_path(base, item["path"])
    fields(item["hashes"], ("words.tsv", "counts.tsv", "ngram.tsv"))
    if not directory.is_dir() or any(p.name not in item["hashes"] for p in directory.iterdir()):
        raise ValueError("learner source must contain only three hashed TSV files")
    for name, digest in item["hashes"].items():
        _track(hashes, directory/name, digest)
    return directory


def validate_output(inputs, output):
    output = Path(output).resolve()
    if any(output == p or output in p.parents for p in inputs.hashes):
        raise ValueError("output conflicts with input or annotation")
    if inputs.learner and (output == inputs.learner or inputs.learner in output.parents):
        raise ValueError("output conflicts with learner source")
    return output
