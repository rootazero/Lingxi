"""Lays out a release for http_fixture.py from built dictionaries.

make_release.py SYNTHETIC_RELEASE BUILT_DATA OUTPUT RELEASE_ID
Files BUILT_DATA has replace the synthetic ones of the same name; sizes and hashes follow.
"""
import hashlib
import json
from pathlib import Path
import shutil
import sys

synthetic, built, output = map(Path, sys.argv[1:4])
release_id = sys.argv[4]
output.mkdir(parents=True, exist_ok=True)
manifest = json.loads((synthetic / "manifest.json").read_text(encoding="utf-8"))
manifest["release_id"] = release_id
for resource in manifest["resources"]:
    name = resource["filename"]
    # Notices stay synthetic: nothing here is distributed.
    source = built / name if resource["kind"] != "license" else synthetic / name
    shutil.copyfile(source if source.is_file() else synthetic / name, output / name)
    data = (output / name).read_bytes()
    resource["version"] = release_id
    resource["byte_length"] = len(data)
    resource["sha256"] = hashlib.sha256(data).hexdigest()
(output / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
