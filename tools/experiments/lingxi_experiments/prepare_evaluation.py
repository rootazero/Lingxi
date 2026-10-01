"""E 批离线数据入口：保留父链、真实完整句子与逐行生成证据。"""
import argparse
from pathlib import Path
from .cli import _inputs
from .evaluation_inputs import prepare_dataset, _descriptor
from .generation import generate
from .json_io import load_json, write_json, sha256, verify_hash
from .process import execute
from .provenance import load_build
from .rows import read_rows


def asset_descriptors(repo):
    source=repo/'assets/eval/manifest.json'
    result=load_json(source)['datasets']
    for item in result:
        for key in ('path','readings'):
            if item[key] is not None:
                item[key]=str((source.parent/item[key]).resolve())
    return result


def eligible(parent, datasets, output):
    output.mkdir()
    excluded={r['sentence'] for d in datasets if d['role']=='acceptance' for r in read_rows(Path(d['path']))}
    rows=read_rows(Path(parent['path']))
    selected=[r for r in rows if r['sentence'] not in excluded]
    path=output/'eligible.tsv'
    path.write_text(''.join(f"{r['sentence']}\t{r['quanpin']}\t{r['xiaohe']}\n" for r in selected),encoding='utf-8')
    original=load_json(Path(parent['readings']))['rows']
    reading=output/'eligible.readings.json'
    write_json(reading,dict(schema_version=1,rows=[dict(original[r['data_row']-1],data_row=i+1) for i,r in enumerate(selected)]))
    write_json(output/'exclusions.json',dict(schema_version=1,parent=parent['id'],
               rows=[dict(r,reason='known acceptance text') for r in rows if r['sentence'] in excluded]))
    return _descriptor(parent['id']+'-eligible',path,reading,'development',parent=parent['id'],
                       source_data_rows=[r['data_row'] for r in selected],exclude_acceptance_overlap=True)


def config(path, manifest, dictionary, ids, schemes):
    write_json(path,dict(schema_version=1,recipe_version=1,manifest=str(manifest),
               dict=dict(path=str(dictionary),sha256=sha256(dictionary)),datasets=ids,schemes=schemes,
               purpose='diagnostic',learning_mode='cold',engine_tunes={},seed=20260930))
    return _inputs(path)


def canonical_check(parent, record, root, source_root):
    path=root/(parent['id']+'-canonical')
    path.mkdir()
    binary=record.data['binaries']['lx-build']['path']
    execute([binary,'keys','--input',parent['path'],'--readings',parent['readings'],
             '--vocab',str(source_root/'data/generated/vocab-base.tsv'),'--out',str(path/'keys.tsv'),
             '--generation-record',str(path/'generation.json')],Path(record.data['repo']),path/'logs')
    actual=read_rows(path/'keys.tsv'); expected=read_rows(Path(parent['path']))
    if [(r['sentence'],r['quanpin'],r['xiaohe']) for r in actual] != [(r['sentence'],r['quanpin'],r['xiaohe']) for r in expected]:
        raise ValueError('Rust canonical encoding differs from historical input')


def generate_parents(datasets, base_manifest, record, output, source_root):
    parents=[d for d in datasets if d['id'].endswith('-eligible') or d['id']=='hand-200']
    children=[]
    for parent in parents:
        source=config(output/(parent['id']+'-generation-config.json'),base_manifest,
                      source_root/'data/out/base.lx',[parent['id']],['quanpin','xiaohe'])
        recipes=[('quanpin','neighbor'),('xiaohe','neighbor'),('quanpin','fuzzy=z_zh,in_ing,n_l')]
        if parent['role']=='development':
            recipes += [('quanpin','abbrev'),('quanpin','partial')]
        for scheme,recipe in recipes:
            dest=output/(parent['id']+'-'+scheme+'-'+recipe.split('=')[0])
            child=generate(source,record,parent['id'],source_root/'data/generated/vocab-base.tsv',
                           source_root/'data/generated/counts/base/unigram.tsv',recipe,scheme,20260930,dest)
            for key in ('path','generation_record'):
                child[key]=str((dest/child[key]).resolve())
            subset='correction' if recipe=='neighbor' else recipe.split('=')[0]
            rows=load_json(Path(child['generation_record']))['rows']
            child['subsets'] += [dict(id=subset,data_rows=[i+1 for i,r in enumerate(rows) if r['changed']])]
            children.append(child)
            print('generated',child['id'],'changed',sum(r['changed'] for r in rows),flush=True)
    return children


def prepare(repo, source_root, build_record, output):
    repo,source_root,output=Path(repo).resolve(),Path(source_root).resolve(),Path(output).resolve()
    record=load_build(build_record,repo)
    if output.exists() and any(output.iterdir()):
        raise ValueError('preparation directory nonempty; retry in a new directory')
    output.mkdir(parents=True,exist_ok=True)
    result=execute([record.data['binaries']['lx-build']['path'],'syllable-table'],repo,output/'table-logs')
    table=dict(line.split('\t') for line in result.stdout.splitlines())
    datasets=asset_descriptors(repo)
    for domain in ('wiki','lccc'):
        parents=prepare_dataset('heldout-'+domain,source_root/f'data/corpus/heldout-{domain}.tsv',table,output/domain)
        datasets.extend(parents)
        canonical_check(parents[0],record,output,source_root)
        print('recovered',domain,'rows',len(read_rows(Path(parents[0]['path']))),flush=True)
    development=[d for d in datasets if d.get('partition')=='development']
    datasets.extend(eligible(d,datasets,output/(d['id']+'-eligible')) for d in development)
    base=output/'manifest-base.json'
    write_json(base,dict(schema_version=1,datasets=datasets))
    datasets += generate_parents(datasets,base,record,output,source_root)
    write_json(output/'manifest.json',dict(schema_version=1,datasets=datasets))
    for item in datasets:
        for key,hash_key in [('path','sha256'),('readings','readings_sha256')]:
            if item.get(key):
                verify_hash(Path(item[key]),item[hash_key])
    write_json(output/'success.json',dict(schema_version=1,build_sha256=sha256(record.path),
               manifest_sha256=sha256(output/'manifest.json'),datasets=[dict(id=d['id'],role=d['role'],
               rows=len(read_rows(Path(d['path']))),sha256=d['sha256']) for d in datasets]))
    return output/'manifest.json'


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    for name in ('repo','source-root','build-record','output'):
        parser.add_argument('--'+name,required=True,type=Path)
    args=parser.parse_args()
    print(prepare(args.repo,args.source_root,args.build_record,args.output))


if __name__=='__main__':
    main()
