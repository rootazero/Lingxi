"""用有构建身份的 Rust 工具生成扰动；保留父集合角色。"""
from dataclasses import replace
from pathlib import Path
import subprocess
from .json_io import load_json, sha256, write_json
from .manifest import validate_output,dataset_from_json,_lineage
from .runner import _check_hashes
from .process import execute


def generate(inputs, record, dataset_id, vocab, unigram, perturb, scheme, seed, output, *, executor=subprocess.run):
    dataset = next((d for d in inputs.datasets if d.id==dataset_id),None)
    if dataset is None or dataset.readings is None:
        raise ValueError("generation requires validated dataset with readings")
    if scheme not in ("quanpin","xiaohe") or type(seed) is not int or not 0<=seed<=2**64-1:
        raise ValueError("invalid generation scheme/seed")
    if perturb not in ("neighbor","abbrev","partial") and not perturb.startswith("fuzzy="):
        raise ValueError("generation supports neighbor, abbrev, partial or fuzzy=rules")
    if perturb in ("abbrev","partial") and scheme != "quanpin":
        raise ValueError("abbreviation and partial generation only apply to quanpin")
    vocab = Path(vocab).resolve()
    unigram = None if unigram is None else Path(unigram).resolve()
    extra = {p:sha256(p) for p in (vocab,unigram) if p is not None}
    source = replace(inputs,hashes=inputs.hashes|extra)
    output = validate_output(source,output)
    if output.exists() and (not output.is_dir() or any(output.iterdir())):
        raise ValueError("generation directory nonempty")
    _check_hashes(source,record)
    output.mkdir(parents=True,exist_ok=True)
    provenance = dict(schema_version=1,recipe_version=1,source_commit=record.data["source_commit"],
                      build_sha256=sha256(record.path),parent=dataset.id,role=dataset.role,
                      inputs={str(p):h for p,h in source.hashes.items()},seed=seed,perturb=perturb,scheme=scheme)
    write_json(output/"provenance.json",provenance)
    argv = [record.data["binaries"]["lx-build"]["path"],"keys","--input",str(dataset.path),"--readings",str(dataset.readings),
            "--vocab",str(vocab),"--out",str(output/"keys.tsv"),"--generation-record",str(output/"generation.json"),
            "--perturb",perturb]
    if unigram:
        argv += ["--unigram",str(unigram)]
    if perturb=="neighbor":
        argv += ["--neighbor-scheme",scheme,"--seed",str(seed)]
    try:
        execute(argv,Path(record.data["repo"]),output/"logs",executor)
        generated = load_json(output/"generation.json")
        if generated["input_sha256"]!=dataset.sha256 or generated["readings_sha256"]!=dataset.readings_sha256:
            raise ValueError("generation source hashes mismatch")
        _check_hashes(source,record)
        child = dict(id=dataset.id+"-"+scheme+"-"+perturb.split("=")[0],path="keys.tsv",sha256=sha256(output/"keys.tsv"),
                     readings=str(dataset.readings),readings_sha256=dataset.readings_sha256,role=dataset.role,input_kind="typed",
                     applicable_schemes=[scheme] if perturb in ("neighbor","abbrev","partial") else list(dataset.applicable_schemes),
                     subsets=list(dataset.subsets),parent=dataset.id,generation_record="generation.json",
                     generation_record_sha256=sha256(output/"generation.json"))
        child_dataset=dataset_from_json(child,output)
        _lineage(child_dataset,inputs.manifest.datasets|{child_dataset.id:child_dataset},dict(source.hashes))
        write_json(output/"dataset.json",child)
        artifacts = {str(p.relative_to(output)):sha256(p) for p in output.rglob("*") if p.is_file()}
        write_json(output/"success.json",dict(schema_version=1,provenance=provenance,artifacts=artifacts))
        return child
    except (ValueError,OSError,TypeError,KeyError) as error:
        write_json(output/"failure.json",dict(schema_version=1,error=str(error)))
        raise
