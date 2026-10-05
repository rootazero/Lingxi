import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from lingxi_experiments.generation import generate
from lingxi_experiments.json_io import sha256
from lingxi_experiments.manifest import load_manifest,validate_inputs
from lingxi_experiments.provenance import build
from tests.common import repository,inputs,fake_build


class GenerationTests(unittest.TestCase):
    def test_generation_rejects_invalid_recipe_before_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            repo=repository(root)
            record=build(repo,root/"build",executor=fake_build)
            source=inputs(root)
            reading=root/"readings.json"
            reading.write_text(json.dumps({"schema_version":1,"rows":[dict(data_row=1,sentence="好的",syllables=["hao","de"],
                  canonical_quanpin="haode",canonical_xiaohe="hcde",tags=[],source="manual")]}))
            manifest=json.loads(source.manifest.path.read_text())
            manifest["datasets"][0].update(readings=reading.name,readings_sha256=sha256(reading))
            source.manifest.path.write_text(json.dumps(manifest))
            source=validate_inputs(load_manifest(source.manifest.path),source.config_path)
            vocab=root/"vocab.tsv"
            vocab.write_text("fixture")
            def executor(argv,**kwargs):
                Path(argv[argv.index("--out")+1]).write_text("好的\tjaode\thcde\n")
                generated=dict(schema_version=1,recipe_version=0,input_sha256=source.datasets[0].sha256,
                     readings_sha256=sha256(reading),rows=[dict(data_row=1,dropped=False,
                         canonical_quanpin="haode",canonical_xiaohe="hcde",typed_quanpin="jaode",typed_xiaohe="hcde",changed=True)])
                Path(argv[argv.index("--generation-record")+1]).write_text(json.dumps(generated))
                return subprocess.CompletedProcess(argv,0,"","")
            with self.assertRaisesRegex(ValueError,"recipe"):
                generate(source,record,"tiny",vocab,None,"neighbor","quanpin",20260930,root/"generated",executor=executor)
            self.assertFalse((root/"generated"/"success.json").exists())
            def fuzzy_executor(argv,**kwargs):
                self.assertNotIn("--seed",argv,"Rust fuzzy generation does not consume randomness")
                result=executor(argv,**kwargs)
                path=Path(argv[argv.index("--generation-record")+1])
                generated=json.loads(path.read_text())
                generated["recipe_version"]=1
                generated["rows"][0].update(typed_quanpin="haode",changed=False)
                path.write_text(json.dumps(generated))
                Path(argv[argv.index("--out")+1]).write_text("好的\thaode\thcde\n")
                return result
            generate(source,record,"tiny",vocab,None,"fuzzy=n_l","quanpin",20260930,root/"fuzzy",executor=fuzzy_executor)
            self.assertTrue((root/"fuzzy"/"success.json").exists())


if __name__ == "__main__":
    unittest.main()
