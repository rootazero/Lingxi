from pathlib import Path
from dataclasses import replace
import json
import tempfile
import unittest
from lingxi_experiments.manifest import _lineage
from lingxi_experiments.models import Dataset
from lingxi_experiments.json_io import sha256


class EligibleInputsTests(unittest.TestCase):
    def test_only_registered_acceptance_texts_may_be_excluded(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def dataset(name, text, role):
                path=root/(name+'.tsv'); path.write_text(text)
                return Dataset(name,path,sha256(path),None,None,role,'canonical',('quanpin',),())
            parent=dataset('dev','你好\tnihao\tnihc\n好的\thaode\thcde\n','development')
            acceptance=dataset('held','好的\thaode\thcde\n','acceptance')
            child=dataset('eligible','你好\tnihao\tnihc\n','development')
            try:
                child=replace(child,parent='dev',source_data_rows=(1,),exclude_acceptance_overlap=True)
            except TypeError:
                self.fail('acceptance overlap exclusion lineage is missing')
            known={d.id:d for d in (parent,acceptance,child)}
            self.assertEqual([r['sentence'] for r in _lineage(child,known,{})],['你好'])
            child.path.write_text('好的\thaode\thcde\n')
            bad=replace(child,sha256=sha256(child.path),source_data_rows=(2,))
            with self.assertRaisesRegex(ValueError,'source_data_rows'):
                _lineage(bad,known|{'eligible':bad},{})
