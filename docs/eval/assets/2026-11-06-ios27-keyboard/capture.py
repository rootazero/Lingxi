"""Capture public native keyboard geometry from the synthetic measurement app."""
import datetime
import hashlib
import json
from pathlib import Path
import subprocess
import sys
from PIL import Image

root = Path(__file__).resolve().parent
udid, name, expected_style, expected_return = sys.argv[1:]
bundle = "local.lingxi.measurement.native-keyboard"
container = subprocess.check_output(
    ["xcrun", "simctl", "get_app_container", udid, bundle, "data"], text=True
).strip()
data = json.loads((Path(container) / "Documents/native-baseline.json").read_text())
assert data["style"] == int(expected_style), "Metadata style does not match capture"
assert data["returnKeyType"] == int(expected_return), "Metadata Return trait does not match capture"
assert data["inputLanguage"] == "zh-Hans", "Not a Chinese input-mode capture"
frame = data["keyboardScreenFrame"]
assert frame["height"] > 100 and frame["width"] > 100, "No visible software keyboard"
meta = root / (name + ".json")
full = root / (name + "-full.png")
crop = root / (name + "-keyboard.png")
meta.write_text(json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", str(full)], check=True)
image = Image.open(full)
scale = data["scale"]
assert image.size == (
    round(data["screenBounds"]["width"] * scale),
    round(data["screenBounds"]["height"] * scale),
), "Screenshot scale does not match reported screen"
box = tuple(round(n * scale) for n in (
    frame["x"], frame["y"], frame["x"] + frame["width"], frame["y"] + frame["height"]
))
image.crop(box).save(crop)
devices = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "--json"], text=True))
identity = next(
    {"runtime": runtime, "simulatorModel": device["name"], "udid": udid}
    for runtime, group in devices["devices"].items() for device in group if device["udid"] == udid
)
manifest = {
    **identity,
    "capturedAtUTC": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "sdk": subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], text=True).strip(),
    "sha256": {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in [meta, full, crop, root / "Sources/App.swift", root / "project.yml"]},
}
(root / (name + "-manifest.json")).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
print(name + ": zh-Hans, " + str(frame["width"]) + "x" + str(frame["height"]) + "pt; scale=" + str(scale) + "; " + identity["simulatorModel"])
