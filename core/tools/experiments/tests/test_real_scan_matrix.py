from pathlib import Path
import json
import tempfile
import unittest
from lingxi_experiments.json_io import sha256
from lingxi_experiments.manifest import load_manifest, validate_inputs
from lingxi_experiments.provenance import build
from lingxi_experiments.scan import Matrix
from tests.common import repository, inputs, fake_build, fake_eval


class RealScanMatrixTests(unittest.TestCase):
    def test_typed_quanpin_target_has_separate_two_scheme_canonical_controls(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            record=build(repository(root),root/'build',executor=fake_build)
            source=inputs(root)
            reading=root/'reading.json'
            reading.write_text(json.dumps(dict(schema_version=1,rows=[dict(data_row=1,sentence='好的',
                syllables=['hao','de'],canonical_quanpin='haode',canonical_xiaohe='hcde',tags=[],source='manual')])))
            manifest=json.loads(source.manifest.path.read_text())
            clean=manifest['datasets'][0]
            clean.update(readings=str(reading),readings_sha256=sha256(reading))
            typed=root/'typed.tsv';typed.write_text('好的\thd\thcde\n')
            manifest['datasets'].append(dict(clean,id='typed',path=str(typed),sha256=sha256(typed),
                                      input_kind='typed',applicable_schemes=['quanpin']))
            source.manifest.path.write_text(json.dumps(manifest))
            config=json.loads(source.config_path.read_text())
            config.update(datasets=['tiny','typed'],schemes=['quanpin','xiaohe'],grid=dict(kind='spelling',
                          axis='abbrev_penalty',clean_datasets=['tiny'],target_datasets={'abbrev_penalty':['typed']}))
            source.config_path.write_text(json.dumps(config))
            try:
                source=validate_inputs(load_manifest(source.manifest.path),source.config_path)
                output=root/'matrix';output.mkdir()
                matrix=Matrix(source,record,output,fake_eval,False)
                result=matrix.point({'abbrev_penalty':-3.5},[source.datasets[1]],'changed',clean=[source.datasets[0]])
            except (TypeError,ValueError) as error:
                self.fail('independent canonical matrix protocol missing: '+str(error))
            self.assertEqual(result.target_matched,2)
            self.assertEqual(result.clean_matched,4)
            self.assertEqual(result.clean_by_scheme,{'quanpin':{'matched':2,'ref_chars':2},
                                                   'xiaohe':{'matched':2,'ref_chars':2}})
            self.assertEqual(len(matrix.runs),3)
