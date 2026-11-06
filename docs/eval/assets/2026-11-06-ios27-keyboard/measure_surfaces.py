"""Reproduce the light-crop surface fixture; no native hit/font measurements.

Run with Python and Pillow 12.2.0:
  python3 -I measure_surfaces.py /absolute/path/to/2026-11-06-ios27-keyboard
Outputs a compact summary and exits nonzero on fixture mismatch; writes no files.
"""
import json
from pathlib import Path
import sys

from PIL import Image


def surfaces(path: Path, scale: int) -> list[dict]:
    """Threshold four-connected visible surfaces, not keyboard touch regions."""
    with Image.open(path) as image:
        width, height = image.size
        mask = bytearray(value >= 254 for value in image.convert("L").tobytes())
    boxes = []
    for seed in range(width * height):
        if not mask[seed]:
            continue
        mask[seed] = 0
        pending = [seed]
        left = right = seed % width
        top = bottom = seed // width
        count = 0
        while pending:
            offset = pending.pop()
            x, y = offset % width, offset // width
            left, right = min(left, x), max(right, x)
            top, bottom = min(top, y), max(bottom, y)
            count += 1
            neighbors = []
            if x > 0:
                neighbors.append(offset - 1)
            if x + 1 < width:
                neighbors.append(offset + 1)
            if y > 0:
                neighbors.append(offset - width)
            if y + 1 < height:
                neighbors.append(offset + width)
            for neighbor in neighbors:
                if mask[neighbor]:
                    mask[neighbor] = 0
                    pending.append(neighbor)
        if (count >= 1000 and left > 0 and top > 0 and right < width - 1
                and bottom < height - 1 and (right - left + 1) / scale >= 25
                and (bottom - top + 1) / scale >= 30):
            boxes.append((top, left, right - left + 1, bottom - top + 1))
    rows = []
    for top in sorted({box[0] for box in boxes}):
        row = sorted(box for box in boxes if box[0] == top)
        rows.append({
            "y": top / scale,
            "height": row[0][3] / scale,
            "surfacesXWidth": [[left / scale, key_width / scale] for _, left, key_width, _ in row],
        })
    return rows


def main() -> None:
    root = Path(sys.argv[1])
    fixture = json.loads((root / "measurements.json").read_text())
    for name, profile in fixture["profiles"].items():
        result = surfaces(root / (name + "-light-return-keyboard.png"), profile["scale"])
        expected = fixture["surfaceAnalysis"][name]
        assert result == expected, f"Visible-surface fixture mismatch: {name}"
        print(f"{name}: PASS; row counts {[len(row['surfacesXWidth']) for row in result]}")


if __name__ == "__main__":
    main()
