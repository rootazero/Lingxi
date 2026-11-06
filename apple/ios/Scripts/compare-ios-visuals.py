#!/usr/bin/env python3
"""Compare actual production UIKit captures to unchanged Task5 native crops.
Uses the already-established Task5 Pillow installation. No downloads. 'retain'
promotes inspected generated evidence; it never edits the native baseline/prose.
"""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from PIL import Image, ImageChops, ImageEnhance, ImageOps, ImageStat

ROOT = Path(__file__).resolve().parents[3]
IOS = ROOT / "apple/ios"
NATIVE = ROOT / "docs/eval/assets/2026-11-06-ios27-keyboard"
# Current-source recaptures are separate; the original reviewed evidence stays immutable.
DURABLE = ROOT / "docs/eval/assets/2026-11-07-ios27-final-fix-canvas"
CAPTURES = IOS / ".build/final-fix/visual-evidence"
COMPARISONS = IOS / ".build/final-fix/visual-comparison"


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def geometry_difference(native: list[float], custom: list[float]) -> list[float]:
    return [b - a for a, b in zip(native, custom)]


def pixel_metrics(native: Image.Image, custom: Image.Image) -> dict:
    if native.size != custom.size:
        raise ValueError(f"size mismatch, refusing resampling: {native.size} != {custom.size}")
    diff = ImageChops.difference(native.convert("RGB"), custom.convert("RGB"))
    red, green, blue = diff.split()
    any_channel = ImageChops.lighter(ImageChops.lighter(red, green), blue)
    different = native.width * native.height - any_channel.histogram()[0]
    return {"meanAbsoluteChannelDifference": sum(ImageStat.Stat(diff).mean) / 3,
            "fractionPixelsDifferent": different / (native.width * native.height),
            "acceptance": "OPEN_REQUIRES_REVIEW"}


def check_capture(stem: str, state: str, newer_than: float) -> dict:
    path = CAPTURES / f"{stem}-{state}.json"
    if not path.is_file() or path.stat().st_mtime < newer_than:
        raise ValueError(f"missing/stale production capture {path.name}; run selected simulator tests")
    metadata = json.loads(path.read_text())
    png = path.with_suffix(".png")
    if digest(png) != metadata["pngSHA256"]:
        raise ValueError(f"production image SHA256 mismatch: {png.name}")
    for relative, expected in metadata["sourceSHA256"].items():
        if digest(ROOT / relative) != expected:
            raise ValueError(f"capture source changed: {relative}; recapture actual canvas")
    if metadata["kind"] != "hostless-production-UIKit-layers" or metadata["materialBackdropCaptured"] is not False:
        raise ValueError(f"wrong capture kind/material claim: {stem}")
    return metadata


def geometry(native: dict, metadata: dict) -> list[dict]:
    result = []
    for measured, row in zip(native["surfaceAnalysis"][metadata["profile"]], metadata["rows"]):
        native_rects = [[x, measured["y"], w, measured["height"]] for x, w in measured["surfacesXWidth"]]
        result.append({"nativeCount": len(native_rects), "productionCount": len(row),
                       "sameIndexDeltasXYWH": [geometry_difference(n, c["visualFrame"]) for n, c in zip(native_rects, row)],
                       "meaning": "left-to-right same-index diagnostics ONLY; differing controls are not semantic key matches"})
    return result


def glyph_evidence(native: Image.Image, custom: Image.Image, baseline: dict, metadata: dict) -> dict:
    # The same ordinary 'q' key, not same-index pairing of unrelated system controls.
    profile, scale = metadata["profile"], metadata["scale"]
    row_index, column = {"iphone": (0, 0), "ipadmini": (0, 0), "ipad11": (0, 1), "ipad13": (1, 1)}[profile]
    row = baseline["surfaceAnalysis"][profile][row_index]
    x, width = row["surfacesXWidth"][column]
    key = metadata["rows"][row_index][column]
    if key["label"] != "q":
        raise ValueError("q glyph correspondence changed; update explicit measurement mapping")
    records = {}
    for name, image, box in [("native", native, [x, row["y"], width, row["height"]]),
                             ("production", custom, key["visualFrame"])]:
        x, y, width, height = box
        crop = [round((x + 5) * scale), round((y + 5) * scale),
                round((x + width - 5) * scale), round((y + height - 5) * scale)]
        ink = ImageOps.grayscale(image.crop(crop)).point(lambda p: 255 if p < 100 else 0).getbbox()
        records[name] = {"qInkBoundsPoints": [(ink[i] + crop[i % 2]) / scale for i in range(4)] if ink else None,
                         "keyFillRGB": image.getpixel((round((x + width / 2) * scale), round((y + 5) * scale)))}
    records["meaning"] = "light-mode luma<100 central q ink, +/-1px; not a native font baseline or font-identity inference"
    records["productionCalculatedBaselineY"] = key["calculatedBaselineY"]
    return records


def compare() -> dict:
    baseline = json.loads((NATIVE / "measurements.json").read_text())
    stamp = IOS / ".build/final-fix/visual-evidence-run"
    if not stamp.is_file():
        raise ValueError("missing visual run marker; run run-ios-gates.sh --simulator")
    marker = stamp.stat().st_mtime
    COMPARISONS.mkdir(parents=True, exist_ok=True)
    records = []
    for profile in baseline["profiles"]:
        for style in ["light", "dark"]:
            for action in ["return", "search"]:
                stem = f"{profile}-{style}-{action}"
                idle = check_capture(stem, "idle", marker)
                composition = check_capture(stem, "composition", marker)
                if not composition["candidateOrder"] or composition["candidateOrder"][0] != "你好":
                    raise ValueError(f"missing actual real-FFI composition capture: {stem}")
                record = {"name": stem, "productionIdleSHA256": idle["pngSHA256"],
                          "productionCompositionSHA256": composition["pngSHA256"],
                          "candidateOrderEvidence": "production order asserted against Rust frame; native baseline is idle, so native candidate order NOT COMPARED"}
                native = next((c for c in baseline["captures"] if c["name"] == stem), None)
                if native:
                    native_path = NATIVE / f"{stem}-keyboard.png"
                    if digest(native_path) != native["cropSHA256"]:
                        raise ValueError(f"native baseline SHA256 mismatch: {stem}")
                    with Image.open(native_path) as a, Image.open(CAPTURES / f"{stem}-idle.png") as b:
                        a, b = a.convert("RGB"), b.convert("RGB")
                        record.update(pixel_metrics(a, b))
                        Image.blend(a, b, 0.5).save(COMPARISONS / f"{stem}-overlay.png")
                        ImageEnhance.Brightness(ImageChops.difference(a, b)).enhance(4).save(COMPARISONS / f"{stem}-difference-x4.png")
                        sample = (a.width // 2, int(8 * idle["scale"]))
                        record["topMaterialSampleRGB"] = {"native": a.getpixel(sample), "production": b.getpixel(sample)}
                        if style == "light":
                            record["qGlyphEvidence"] = glyph_evidence(a, b, baseline, idle)
                    record["nativeSHA256"] = native["cropSHA256"]
                    record["rowGeometryLogicalPoints"] = geometry(baseline, idle)
                else:
                    record["acceptance"] = "NATIVE_CONTEXT_NOT_CAPTURED"
                records.append(record)
    result = {"schema": 1, "kind": "hostless-production-versus-reused-native", "acceptance": "OPEN_REQUIRES_REVIEW",
              "nativeMeasurementsSHA256": digest(NATIVE / "measurements.json"),
              "toolchain": subprocess.check_output(["xcodebuild", "-version"], text=True).strip(),
              "sourceSHA256": idle["sourceSHA256"], "records": records,
              "limitations": ["No installed keyboard, hardware, real Spotlight or system Full Access toggle.",
                  "All custom sizes are trait-overridden renders on the selected iPhone simulator; NOT iPad runtime captures.",
                  "Core Animation renders the actual production canvas. UIVisualEffectView system blur/backdrop is NOT CAPTURED. Synthetic systemBackground differs from native host; metrics include that confound.",
                  "Fonts: production font metrics/calculated baseline retained per key. Native font baseline NOT MEASURED; do not infer parity from glyph bounds.",
                  "Eight matching native contexts: light ordinary and dark search for each profile. Other eight custom contexts have no matching native crop.",
                  "Pixel equality/nonempty rendering is never automatic visual acceptance. Strict native UI principle remains unchanged."]}
    (COMPARISONS / "comparison.json").write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    print("32 production canvases verified; 8 native-matched overlays/differences; 8 unmatched idle contexts. Visual acceptance OPEN.")
    return result


def retain() -> None:
    compare()
    for directory, target in [(CAPTURES, DURABLE / "captures"), (COMPARISONS, DURABLE / "comparisons")]:
        target.mkdir(parents=True, exist_ok=True)
        for path in directory.iterdir():
            if path.suffix in [".png", ".json"]:
                shutil.copyfile(path, target / path.name)
    print(f"Retained lawful canvas-only evidence under {DURABLE}; native evidence unchanged")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["compare"]:
            compare()
        elif sys.argv[1:] == ["retain"]:
            retain()
        else:
            raise ValueError("usage: compare-ios-visuals.py compare | retain (after visual inspection)")
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"visual evidence FAILED: {error}")
