"""串行开发扫描；每点隔离，先冻结矩阵再保留原始执行证据。"""
from dataclasses import asdict, replace
import math
from pathlib import Path
import subprocess
from .grid import GRIDS, DEFAULTS, ScanResult, choose_candidate, extensions, _clean_ok
from .json_io import load_json, write_json, sha256
from .manifest import validate_output
from .models import RunConfig
from .reporting import dataset_summary
from .runner import run, _check_hashes, _identity, _resume
from .scan_config import validate_grid
from .summary import write_summary


class Matrix:
    def __init__(self, inputs, record, output, executor, resume):
        self.inputs,self.record,self.output,self.executor,self.resume = inputs,record,output,executor,resume
        self.runs,self.rows = [],[]
        self.previous = load_json(output/"matrix.json") if resume and (output/"matrix.json").exists() else []

    def evaluate(self, dataset, scheme, values, variant="typed", inputs=None):
        source = inputs or self.inputs
        engine = source.config["engine_tunes"] | {n:v for n,v in values.items() if n.endswith("_penalty")}
        learner = source.config.get("learner_config",{}) | {n:v for n,v in values.items() if n.startswith("personal_")}
        if source.config['learning_mode']=='cold':
            learner={}
        config = RunConfig(dataset.id,scheme,source.config["learning_mode"],engine,learner,source.config["seed"],variant)
        index = len(self.runs)
        name = f"subrun-{index+1:05}"
        if index < len(self.previous):
            previous = self.previous[index]
            if previous["config"] != asdict(config):
                raise ValueError("expanded matrix resume identity mismatch")
            name = previous["directory"]
        directory = self.output/name
        if self.resume and directory.exists() and any(directory.iterdir()) and not (directory/"success.json").exists():
            # 保留失败目录；恢复只复用成功点，重试点另用新目录。
            base = f"subrun-{index+1:05}"
            attempt = 1
            while (self.output/f"{base}-retry-{attempt:03}").exists():
                attempt += 1
            directory = self.output/f"{base}-retry-{attempt:03}"
        self.runs.append(dict(directory=directory.name,config=asdict(config),origin_data_rows=list(dataset.source_data_rows)))
        write_json(self.output/"matrix.json",self.runs)
        run(config,source,self.record,directory,executor=self.executor,resume=self.resume)
        report = load_json(directory/"report.json")
        summary,rows = dataset_summary(dataset,report,variant=variant)
        self.rows.extend(dict(row,run=directory.name,values=values,variant=variant) for row in rows)
        return report,summary[-1],directory

    def canonical(self, datasets, values):
        groups={}
        for dataset in datasets:
            for scheme in self.inputs.config['schemes']:
                if scheme not in dataset.applicable_schemes:
                    continue
                _,summary,_=self.evaluate(dataset,scheme,values,'canonical')
                _add(groups,scheme,summary['totals'])
        return groups

    def mounted_cross(self, directory, datasets, scheme, values):
        copied_source=directory/'learner'
        hashes=self.inputs.hashes | {p:sha256(p) for p in copied_source.iterdir() if p.is_file()}
        mounted=replace(self.inputs,learner=copied_source,hashes=hashes,
                        config=self.inputs.config | {'learning_mode':'learner'})
        groups={}
        for dataset in datasets:
            _,summary,_=self.evaluate(dataset,scheme,values,inputs=mounted)
            _add(groups,scheme,summary['totals'])
        return groups

    def point(self, values, datasets, subset=None, cross=(), clean=()):
        counts = dict(clean_matched=0,clean_ref_chars=0,target_matched=0,target_exact=0)
        cross_groups={}
        pending_cross=[]
        for dataset in datasets:
            for scheme in self.inputs.config["schemes"]:
                if scheme not in dataset.applicable_schemes:
                    continue
                report,target,directory = self.evaluate(dataset,scheme,values)
                metrics = target["totals"] if subset is None else target["subsets"].get(subset)
                if metrics is None or not metrics["evaluated"]:
                    raise ValueError("target subset absent or has zero evaluated samples")
                counts["target_matched"] += metrics["matched"]
                counts["target_exact"] += metrics["exact"]
                for name,value in values.items():
                    actual = report["engine_config" if name.endswith("_penalty") else "learner_config"][name]
                    if not math.isclose(actual,value,rel_tol=1e-6,abs_tol=1e-6):
                        raise ValueError(f"effective configuration differs: {name}")
                if cross:
                    pending_cross.append((directory,scheme))
        clean_groups=self.canonical(clean or datasets,values)
        for directory,scheme in pending_cross:
            for key,metric in self.mounted_cross(directory,cross,scheme,values).items():
                _add(cross_groups,key,dict(metric,evaluated=1))
        counts['clean_matched']=sum(m['matched'] for m in clean_groups.values())
        counts['clean_ref_chars']=sum(m['ref_chars'] for m in clean_groups.values())
        return ScanResult(values,**counts,clean_by_scheme=clean_groups,cross_by_scheme=cross_groups,
                          cross_matched=sum(m['matched'] for m in cross_groups.values()) if cross else None,
                          cross_ref_chars=sum(m['ref_chars'] for m in cross_groups.values()) if cross else None)


def _add(groups,scheme,totals):
    if not totals['evaluated'] or not totals['ref_chars']:
        raise ValueError('clean/cross control has zero evaluated samples')
    metric=groups.setdefault(scheme,dict(matched=0,ref_chars=0))
    for key in ('matched','ref_chars'):
        metric[key]+=totals[key]


def _spelling(matrix, grid, datasets):
    axes = grid.get("axes",[grid.get("axis")])
    defaults = {axis:float(matrix.inputs.config["engine_tunes"].get(axis,DEFAULTS[axis])) for axis in axes}
    selections,results,boundaries = {},{},{}
    clean=[d for d in datasets if d.id in grid.get('clean_datasets',[])]
    for axis in axes:
        targets=[d for d in datasets if d.id in grid['target_datasets'][axis]] if clean else datasets
        subset = 'changed' if clean else grid.get("target_subset",axis.removesuffix("_penalty"))
        baseline = matrix.point({axis:defaults[axis]},targets,subset,clean=clean)
        points = [baseline]
        for value in GRIDS[axis]:
            if value != defaults[axis]:
                points.append(matrix.point({axis:value},targets,subset,clean=clean))
        for _ in range(3):  # 两次负向外扩，加一次零边界诊断；固定上限。
            scores = {p.values[axis]:(p.target_matched,p.target_exact) for p in points}
            extra = extensions(axis,scores)
            if not extra:
                break
            points.extend(matrix.point({axis:value},targets,subset,clean=clean) for value in extra)
        selection = choose_candidate(points,{axis:defaults[axis]},baseline=baseline)
        selections[axis] = asdict(selection)
        results[axis] = [asdict(p) for p in points]
        scores = {p.values[axis]:(p.target_matched,p.target_exact) for p in points}
        low = min(scores)
        boundaries[axis] = "boundary_unconverged" if low==-11.5 and scores[low]>scores.get(-9.2,(-1,-1)) else "measured_grid"
    if len(axes)==1:
        selection = selections[axes[0]]
    else:
        values = {axis:selections[axis]["values"][axis] for axis in axes}
        targets=[d for d in datasets if d not in clean]
        baseline = matrix.point(defaults,targets,'changed' if clean else None,clean=clean)
        combined = matrix.point(values,targets,'changed' if clean else None,clean=clean)
        selected = choose_candidate([baseline,combined],defaults,baseline=baseline,
                                    combination_valid=_clean_ok(combined,baseline))
        selection = asdict(selected)
        results["combination"] = [asdict(baseline),asdict(combined)]
    return dict(selection=selection,axes=selections,results=results,boundaries=boundaries)


def _learning(matrix, grid, datasets):
    training = [next(d for d in datasets if d.id==grid["training_dataset"])]
    cross = [d for d in datasets if d.id in grid["cross_domain_datasets"]]
    # 同文本不能被称为独立跨域开发集，规范读音不改变文本身份。
    from .rows import read_rows
    texts = {r["sentence"] for r in read_rows(training[0].path)}
    if any(texts & {r["sentence"] for r in read_rows(d.path)} for d in cross):
        raise ValueError("training and cross-domain development texts overlap")
    defaults = {n:float(matrix.inputs.config.get("learner_config",{}).get(n,DEFAULTS[n])) for n in ("personal_k","personal_mu_cap")}
    cold_source=replace(matrix.inputs,learner=None,config=matrix.inputs.config | {'learning_mode':'cold'})
    cold_groups={}
    for dataset in cross:
        for scheme in matrix.inputs.config['schemes']:
            _,summary,_=matrix.evaluate(dataset,scheme,{},inputs=cold_source)
            _add(cold_groups,scheme,summary['totals'])
    cold=ScanResult({},0,0,0,0,cross_matched=sum(m['matched'] for m in cold_groups.values()),
                    cross_ref_chars=sum(m['ref_chars'] for m in cold_groups.values()),cross_by_scheme=cold_groups)
    baseline = matrix.point(defaults,training,cross=cross)
    points = [baseline]
    for k in GRIDS["personal_k"]:
        for mu in GRIDS["personal_mu_cap"]:
            value = dict(personal_k=k,personal_mu_cap=mu)
            if value!=defaults:
                points.append(matrix.point(value,training,cross=cross))
    for _ in range(2):
        scores = {}
        for point in points:
            k = point.values["personal_k"]
            scores[k] = max(scores.get(k,(-1,-1)),(point.target_matched,point.target_exact))
        extra = extensions("personal_k",scores)
        if not extra:
            break
        for k in extra:
            for mu in GRIDS["personal_mu_cap"]:
                points.append(matrix.point(dict(personal_k=k,personal_mu_cap=mu),training,cross=cross))
    selection = choose_candidate(points,defaults,baseline=baseline,cross_baseline=cold)
    k = max(p.values["personal_k"] for p in points)
    boundary = "boundary_unconverged" if k==2048 and selection.values["personal_k"]==k else "measured_grid"
    mu = selection.values["personal_mu_cap"]
    return dict(selection=asdict(selection),cross_cold=asdict(cold),results=[asdict(p) for p in points],boundaries={"personal_k":boundary,
                "personal_mu_cap":"constraint_boundary" if mu in (.1,.5,0,1) else "inside_grid"},experiment="reconstructed_learning_experiment")


def scan(inputs, record, output, *, executor=subprocess.run, resume=False):
    grid = validate_grid(inputs.config.get("grid"),inputs.config)
    if any(d.role!="development" or d.readings is None for d in inputs.datasets):
        raise ValueError("scan requires development datasets with complete readings")
    output = validate_output(inputs,output)
    _check_hashes(inputs,record)
    identity = _identity(RunConfig("matrix","matrix",inputs.config["learning_mode"],inputs.config["engine_tunes"],
                                   inputs.config.get("learner_config",{}),inputs.config["seed"]),inputs,record)
    if output.exists() and any(output.iterdir()):
        if resume and (output/"success.json").is_file():
            return _resume(output,identity)
        if not resume or not (output/"provenance.json").is_file() or load_json(output/"provenance.json")!=identity:
            raise ValueError("scan directory nonempty or resume identity mismatch")
    output.mkdir(parents=True,exist_ok=True)
    write_json(output/"provenance.json",identity)
    matrix = Matrix(inputs,record,output,executor,resume)
    try:
        result = _spelling(matrix,grid,inputs.datasets) if grid["kind"]=="spelling" else _learning(matrix,grid,inputs.datasets)
        write_json(output/"selection.json",result)
        write_summary(output,matrix.rows)
        _check_hashes(inputs,record)
        artifacts = {str(p.relative_to(output)):sha256(p) for p in sorted(output.rglob("*"))
                     if p.is_file() and p not in (output/"success.json",output/"failure.json")}
        # 父矩阵采用相同恢复契约，报告文件别名只供统一收据验证。
        shutil_report = output/"report.json"
        write_json(shutil_report,result)
        (output/"report.md").write_bytes((output/"summary.md").read_bytes())
        artifacts.update({n:sha256(output/n) for n in ("report.json","report.md")})
        success = {"schema_version":1,"identity":identity,"artifacts":artifacts,**result}
        write_json(output/"success.json",success)
        return success
    except (ValueError,OSError,TypeError,KeyError) as error:
        write_json(output/"failure.json",dict(schema_version=1,identity=identity,error=str(error)))
        raise
