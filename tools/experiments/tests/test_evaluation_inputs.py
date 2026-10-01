import importlib
from pathlib import Path
import tempfile
import unittest


class EvaluationInputsTests(unittest.TestCase):
    def module(self):
        try:
            return importlib.import_module('lingxi_experiments.evaluation_inputs')
        except ModuleNotFoundError:
            self.fail('real evaluation input preparation is missing')

    def test_keys_jointly_disambiguate_xiaohe_collisions_and_keep_manual_reading(self):
        recover = self.module().recover_reading
        table = {'tou':'tz','fa':'fa','zhang':'vh','chang':'ih','le':'le','lo':'lo','luo':'lo'}
        self.assertEqual(recover('toufazhangchangle','tzfavhihle',table),
                         ['tou','fa','zhang','chang','le'])
        self.assertEqual(recover('luo','lo',table),['luo'])

    def test_zero_and_multiple_key_solutions_are_rejected(self):
        recover = self.module().recover_reading
        with self.assertRaisesRegex(ValueError,'unique'):
            recover('abc','xxxx',{'a':'xx','ab':'xx','bc':'xx','c':'xx'})
        with self.assertRaisesRegex(ValueError,'unique'):
            recover('abc','zz',{'a':'xx'})

    def test_partition_artifacts_preserve_duplicate_text_and_source_row_mapping(self):
        module = self.module()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root/'source.tsv'
            source.write_text('# comment\n你好\tnihao\tnihc\n\n好的\thaode\thcde\n你好\tnihao\tnihc\n')
            result = module.prepare_dataset('local',source,{'hao':'hc','de':'de','ni':'ni'},root/'out')
            import json
            development,acceptance = result[1:]
            groups = {d['partition']:d for d in (development,acceptance)}
            self.assertEqual(groups['development']['source_data_rows'],[1,3])
            self.assertEqual(groups['acceptance']['source_data_rows'],[2])
            read = json.loads(Path(development['readings']).read_text())['rows']
            self.assertEqual([r['data_row'] for r in read],[1,2])
            self.assertEqual([r['sentence'] for r in read],['你好','你好'])
            self.assertEqual(source.read_text().splitlines()[0],'# comment')

    def test_failed_recovery_leaves_only_explicit_blockers(self):
        module = self.module()
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp); source=root/'bad.tsv'
            source.write_text('坏\tabc\txx\n')
            with self.assertRaisesRegex(ValueError,'block'):
                module.prepare_dataset('bad',source,{'a':'xx'},root/'out')
            import json
            blocked=json.loads((root/'out/blockers.json').read_text())
            self.assertEqual(blocked['rows'][0]['data_row'],1)
            self.assertFalse((root/'out/development.tsv').exists())
