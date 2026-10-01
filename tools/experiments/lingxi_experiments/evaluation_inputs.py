"""历史双方案键对的唯一读音恢复与固定分区；不重选字典读音。"""
from functools import lru_cache
from pathlib import Path
from .json_io import sha256, write_json
from .partition import RECIPE, partition_rows
from .rows import read_rows


def recover_reading(quanpin, xiaohe, table):
    if not quanpin or not xiaohe or len(xiaohe) % 2:
        raise ValueError('keys require a unique canonical reading')
    candidates = {}
    for name, pair in table.items():
        candidates.setdefault(pair, []).append(name)

    @lru_cache(None)
    def visit(q, x):
        if x == len(xiaohe):
            return [()] if q == len(quanpin) else []
        result = []
        for name in candidates.get(xiaohe[x:x+2], []):
            if quanpin.startswith(name, q):
                for tail in visit(q+len(name), x+2):
                    result.append((name, *tail))
                    if len(result) >= 2:
                        return result
        return result

    result = visit(0, 0)
    if len(result) != 1:
        raise ValueError('keys require a unique canonical reading')
    return list(result[0])


def recover_rows(rows, table):
    readings, blocked = [], []
    for row in rows:
        try:
            syllables = recover_reading(row['quanpin'], row['xiaohe'], table)
        except ValueError as error:
            blocked.append(dict(row, error=str(error)))
            continue
        readings.append(dict(data_row=row['data_row'], sentence=row['sentence'],
                             syllables=syllables, canonical_quanpin=row['quanpin'],
                             canonical_xiaohe=row['xiaohe'], tags=[], source='legacy-keys'))
    return readings, blocked


def _descriptor(name, path, reading, role, **extra):
    return dict(id=name, path=str(path.resolve()), sha256=sha256(path),
                readings=str(reading.resolve()), readings_sha256=sha256(reading),
                role=role, input_kind='canonical', applicable_schemes=['quanpin','xiaohe'],
                subsets=[], **extra)


def prepare_dataset(name, source, table, output):
    source, output = Path(source).resolve(), Path(output).resolve()
    if output.exists() and any(output.iterdir()):
        raise ValueError('input preparation directory nonempty')
    rows = read_rows(source)
    readings, blocked = recover_rows(rows, table)
    output.mkdir(parents=True, exist_ok=True)
    if blocked:
        write_json(output/'blockers.json',dict(schema_version=1,source=str(source),
                                             source_sha256=sha256(source),rows=blocked))
        raise ValueError(f'blocked reading recovery: {len(blocked)} rows')
    reading = output/'historical.readings.json'
    write_json(reading, dict(schema_version=1,rows=readings))
    result = [_descriptor(name, source, reading, 'historical')]
    partitions = partition_rows(rows)
    for role in ('development','acceptance'):
        selected = getattr(partitions,role)
        path = output/(role+'.tsv')
        path.write_text(''.join(f"{r['sentence']}\t{r['quanpin']}\t{r['xiaohe']}\n" for r in selected),encoding='utf-8')
        reading = output/(role+'.readings.json')
        annotations = [dict(readings[r['data_row']-1],data_row=i+1) for i,r in enumerate(selected)]
        write_json(reading,dict(schema_version=1,rows=annotations))
        result.append(_descriptor(name+'-'+role,path,reading,role,parent=name,partition=role,
                                  partition_recipe=RECIPE,source_data_rows=[r['data_row'] for r in selected]))
    return result
