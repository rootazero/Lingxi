"""真实 E 批扫描配置与执行；配置一旦落盘即不可按结果改写。"""
import argparse
from pathlib import Path
from .cli import _inputs
from .grid import DEFAULTS
from .json_io import load_json, write_json, sha256
from .provenance import load_build
from .scan import scan

FLAGS={'correction_enabled':1,'fuzzy_z_zh':1,'fuzzy_in_ing':1,'fuzzy_n_l':1}


def save_config(path, value):
    if path.exists():
        if load_json(path)!=value:
            raise ValueError('frozen config already exists with different content')
    else:
        write_json(path,value)
    return _inputs(path)


def spelling_groups(manifest):
    datasets=load_json(manifest)['datasets']
    clean=[d['id'] for d in datasets if d['id'].endswith('-eligible')]
    groups={}
    for axis,recipe in [('abbrev_penalty','abbrev'),('partial_penalty','partial'),
                        ('fuzzy_penalty','fuzzy'),('correction_penalty','neighbor')]:
        groups[axis]=[d['id'] for d in datasets if d['role']=='development' and d['input_kind']=='typed'
                      and d['id'].endswith('-'+recipe)]
    return clean,groups


def common(manifest,dictionary):
    return dict(schema_version=1,recipe_version=1,manifest=str(manifest),
                dict=dict(path=str(dictionary),sha256=sha256(dictionary)),schemes=['quanpin','xiaohe'],
                purpose='scan',seed=20260930)


def run_scans(repo,manifest,dictionary,build_record,output,resume=False):
    output=Path(output).resolve()
    output.mkdir(parents=True,exist_ok=True)
    record=load_build(build_record,repo)
    manifest,dictionary=Path(manifest).resolve(),Path(dictionary).resolve()
    base=common(manifest,dictionary)
    clean,targets=spelling_groups(manifest)
    spelling=base | dict(datasets=clean+[n for ids in targets.values() for n in ids],
              learning_mode='cold',engine_tunes=FLAGS,grid=dict(kind='spelling',axes=list(targets),
              clean_datasets=clean,target_datasets=targets))
    inputs=save_config(output/'spelling.json',spelling)
    print('start real spelling grid',flush=True)
    spelled=scan(inputs,record,output/'spelling-matrix',resume=resume)
    print('spelling selection',spelled['selection'],flush=True)
    learning=base | dict(datasets=clean,learning_mode='learn',engine_tunes=spelled['selection']['values'],
              learner_config=dict(personal_k=8,personal_mu_cap=.5),grid=dict(kind='learning',
              training_dataset='heldout-lccc-development-eligible',
              cross_domain_datasets=['heldout-wiki-development-eligible']))
    inputs=save_config(output/'learning.json',learning)
    print('start reconstructed real learning grid',flush=True)
    learned=scan(inputs,record,output/'learning-matrix',resume=resume)
    print('learning selection',learned['selection'],flush=True)
    draft=dict(schema_version=1,source_commit=record.data['source_commit'],build_sha256=sha256(record.path),
               manifest_sha256=sha256(manifest),engine_tunes=spelled['selection']['values'],
               learner_config=learned['selection']['values'],spelling_reason=spelled['selection']['reason'],
               learning_reason=learned['selection']['reason'],status='pending_development_interaction_check',
               evidence={name:sha256(output/name/'selection.json') for name in ('spelling-matrix','learning-matrix')})
    write_json(output/'candidate-config.json',draft)
    return draft


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('repo','manifest','dictionary','build-record','output'):
        parser.add_argument('--'+name,required=True,type=Path)
    parser.add_argument('--resume',action='store_true')
    args=parser.parse_args()
    run_scans(args.repo,args.manifest,args.dictionary,args.build_record,args.output,args.resume)


if __name__=='__main__':
    main()
