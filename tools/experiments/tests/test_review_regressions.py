"""独立终审发现的真实身份与零样本边界。"""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from dataclasses import replace
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.cli import main
from lingxi_experiments.manifest import load_manifest,validate_inputs
from lingxi_experiments.json_io import sha256
from lingxi_experiments.provenance import build
from lingxi_experiments.runner import run
from lingxi_experiments.models import RunConfig
from lingxi_experiments.grid import ScanResult,choose_candidate
from tests.common import repository,inputs,fake_build,fake_eval


class ReviewRegressions(unittest.TestCase):
    def test_acceptance_alias_copy_and_unparented_subset_cannot_scan(self):
        repo=Path(__file__).resolve().parents[3]
        manifest=repo/'assets/eval/manifest.json'
        original=json.loads(manifest.read_text())['datasets'][0]
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp); source=inputs(root)
            request=source.config|{'manifest':str(manifest),'datasets':['alias']}
            data=manifest.parent/original['path']
            for mode in ('same-path','copy','subset'):
                with self.subTest(mode=mode):
                    alias=dict(original,id='alias',role='development',path=str(data),
                               readings=str(manifest.parent/original['readings']))
                    if mode!='same-path':
                        copied=root/(mode+'.tsv')
                        copied.write_bytes(data.read_bytes() if mode=='copy' else data.read_bytes().splitlines(keepends=True)[-1])
                        alias.update(path=str(copied),sha256=sha256(copied),readings=None,readings_sha256=None,subsets=[])
                    source.config_path.write_text(json.dumps(request|{'external_datasets':[alias]}))
                    with self.assertRaisesRegex(ValueError,'role|acceptance|overlap'):
                        validate_inputs(load_manifest(manifest),source.config_path)

    def test_summary_rejects_changed_manifest_and_data_with_unchanged_config(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp); repo=repository(root)
            record=build(repo,root/'build',executor=fake_build); source=inputs(root)
            run(RunConfig('tiny','quanpin'),source,record,root/'run',executor=fake_eval)
            before=source.config_path.read_bytes()
            source.datasets[0].path.write_text('你好\tnihao\tnihc\n')
            manifest=json.loads(source.manifest.path.read_text())
            manifest['datasets'][0].update(sha256=sha256(source.datasets[0].path),subsets=[{'id':'new','data_rows':[1]}])
            source.manifest.path.write_text(json.dumps(manifest))
            self.assertEqual(before,source.config_path.read_bytes())
            self.assertEqual(main(['summarize','--config',str(source.config_path),'--dataset','tiny',
                                  '--run',str(root/'run'),'--output',str(root/'summary')]),1)
            self.assertFalse((root/'summary/summary.json').exists())

    def test_generated_runtime_inputs_are_frozen_before_process(self):
        for changed in ('canonical.tsv','learner-config.json'):
            with self.subTest(changed=changed), tempfile.TemporaryDirectory() as tmp:
                root=Path(tmp); repo=repository(root)
                record=build(repo,root/'build',executor=fake_build); source=inputs(root,'learn')
                readings=root/'readings.json'
                readings.write_text(json.dumps({'schema_version':1,'rows':[dict(data_row=1,sentence='好的',
                    syllables=['hao','de'],canonical_quanpin='haode',canonical_xiaohe='hcde',tags=[],source='manual')]}))
                dataset=replace(source.datasets[0],readings=readings,readings_sha256=sha256(readings))
                source=replace(source,datasets=(dataset,),hashes=source.hashes|{readings:sha256(readings)})
                def mutate(argv,**kwargs):
                    target=root/'run'/changed
                    if changed=='canonical.tsv': target.write_text('好的\txingde\txkde\n')
                    else: target.write_text('{"schema_version":1,"personal_k":512}')
                    return fake_eval(argv,**kwargs)
                with self.assertRaisesRegex(ValueError,'hash'):
                    run(RunConfig('tiny','quanpin','learn',variant='canonical'),source,record,root/'run',executor=mutate)
                self.assertFalse((root/'run/success.json').exists())

    def test_zero_clean_control_cannot_select_configuration(self):
        defaults={'abbrev_penalty':-3.5}
        baseline=ScanResult(defaults,0,0,0,0)
        improved=ScanResult({'abbrev_penalty':-2.5},0,0,22,1)
        with self.assertRaisesRegex(ValueError,'clean.*zero|clean.*samples'):
            choose_candidate([baseline,improved],defaults)


if __name__=='__main__': unittest.main()
