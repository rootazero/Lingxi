from pathlib import Path
import json
import sys
import tempfile
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.scan import scan
from lingxi_experiments.scan import Matrix
from lingxi_experiments.provenance import build
from lingxi_experiments.manifest import validate_inputs, load_manifest
from tests.common import repository, inputs, fake_build, fake_eval


class ScanTests(unittest.TestCase):
    def test_serial_scan_keeps_default_for_identical_samples_and_writes_matrix(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = repository(root)
            record = build(repo,root/"build",executor=fake_build)
            source = inputs(root)
            readings = root/"readings.json"
            readings.write_text(json.dumps({"schema_version":1,"rows":[{"data_row":1,"sentence":"好的",
                "syllables":["hao","de"],"canonical_quanpin":"haode","canonical_xiaohe":"hcde",
                "tags":["abbrev"],"source":"manual"}]}))
            from lingxi_experiments.json_io import sha256
            manifest = json.loads(source.manifest.path.read_text())
            manifest["datasets"][0].update(readings=readings.name,readings_sha256=sha256(readings),
                                           subsets=[{"id":"abbrev","tags":["abbrev"]}])
            source.manifest.path.write_text(json.dumps(manifest))
            config = json.loads(source.config_path.read_text())
            config["grid"] = {"kind":"spelling","axis":"abbrev_penalty","target_subset":"abbrev"}
            source.config_path.write_text(json.dumps(config))
            source = validate_inputs(load_manifest(source.manifest.path),source.config_path)
            result = scan(source,record,root/"scan",executor=fake_eval)
            self.assertEqual(result["selection"]["reason"],"no_difference")
            self.assertEqual(result["selection"]["values"],{"abbrev_penalty":-3.5})
            self.assertTrue((root/"scan"/"matrix.json").exists())
            self.assertTrue((root/"scan"/"summary.csv").exists())
            self.assertTrue((root/"scan"/"success.json").exists())
            # 完整恢复不重跑；故意让执行器失败，若被调用则测试失败。
            def must_not_execute(*args,**kwargs):
                self.fail("completed resume must not execute")
            scan(source,record,root/"scan",resume=True,executor=must_not_execute)
            calls=0
            def fail_second(argv,**kwargs):
                nonlocal calls
                calls+=1
                if calls==2:
                    import subprocess
                    return subprocess.CompletedProcess(argv,1,"","injected failure")
                return fake_eval(argv,**kwargs)
            with self.assertRaises(ValueError):
                scan(source,record,root/"partial",executor=fail_second)
            scan(source,record,root/"partial",resume=True,executor=fake_eval)
            self.assertTrue((root/"partial"/"subrun-00002"/"failure.json").exists())
            self.assertTrue((root/"partial"/"subrun-00002-retry-001"/"success.json").exists())

    def test_learning_point_reopens_and_mounts_independent_cross_domain_copy(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            repo=repository(root)
            record=build(repo,root/"build",executor=fake_build)
            source=inputs(root,"learn")
            from lingxi_experiments.json_io import sha256
            manifest=json.loads(source.manifest.path.read_text())
            reading=root/"train.readings.json"
            reading.write_text(json.dumps({"schema_version":1,"rows":[dict(data_row=1,sentence="好的",syllables=["hao","de"],
                 canonical_quanpin="haode",canonical_xiaohe="hcde",tags=[],source="manual")]}))
            manifest["datasets"][0].update(readings=reading.name,readings_sha256=sha256(reading))
            cross=root/"cross.tsv"
            cross.write_text("你好\tnihao\tnihc\n")
            cross_reading=root/"cross.readings.json"
            cross_reading.write_text(json.dumps({"schema_version":1,"rows":[dict(data_row=1,sentence="你好",syllables=["ni","hao"],
                 canonical_quanpin="nihao",canonical_xiaohe="nihc",tags=[],source="manual")]}))
            manifest["datasets"].append(dict(manifest["datasets"][0],id="cross",path=cross.name,sha256=sha256(cross),
                                            readings=cross_reading.name,readings_sha256=sha256(cross_reading)))
            source.manifest.path.write_text(json.dumps(manifest))
            config=json.loads(source.config_path.read_text())
            config.update(datasets=["tiny","cross"],grid={"kind":"learning","training_dataset":"tiny","cross_domain_datasets":["cross"]})
            source.config_path.write_text(json.dumps(config))
            source=validate_inputs(load_manifest(source.manifest.path),source.config_path)
            output=root/"matrix"
            output.mkdir()
            matrix=Matrix(source,record,output,fake_eval,False)
            result=matrix.point({"personal_k":512,"personal_mu_cap":.2},[source.datasets[0]],cross=[source.datasets[1]])
            self.assertEqual(result.cross_matched,2)
            self.assertEqual(result.cross_ref_chars,2)
            self.assertEqual(len(matrix.runs),3)
            self.assertEqual(matrix.runs[-1]["config"]["learning_mode"],"learner")
            self.assertEqual(matrix.runs[-1]["config"]["learner_config"]["personal_k"],512)

    def test_scan_rejects_acceptance_and_unknown_grid_before_running(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            repo=repository(root)
            record=build(repo,root/"build",executor=fake_build)
            source=inputs(root)
            config=json.loads(source.config_path.read_text())
            config["grid"]={"kind":"spelling","axis":"abbrev_penalty","unknown":1}
            source.config_path.write_text(json.dumps(config))
            with self.assertRaises(ValueError):
                source=validate_inputs(load_manifest(source.manifest.path),source.config_path)
                scan(source,record,root/"scan",executor=fake_eval)
            self.assertFalse((root/"scan").exists())


if __name__ == "__main__":
    unittest.main()
