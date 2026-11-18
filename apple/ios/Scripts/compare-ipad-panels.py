#!/usr/bin/env python3
"""Compare native iPad keyboard crops without rescaling either screenshot."""

import argparse
import hashlib
import json
from pathlib import Path

from PIL import Image, ImageChops, ImageStat


def parse_box(values):
    box = tuple(int(value) for value in values)
    if len(box) != 4 or box[2] <= 0 or box[3] <= 0:
        raise ValueError("crop boxes must be X Y W H with positive width and height")
    return box


def crop_image(path, box):
    image = Image.open(path).convert("RGB")
    x, y, width, height = box
    if x < 0 or y < 0 or x + width > image.width or y + height > image.height:
        raise ValueError(f"crop {box} is outside image {path} ({image.width}x{image.height})")
    return image.crop((x, y, x + width, y + height))


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def compare_images(reference, actual, reference_box, actual_box, output):
    reference = Path(reference).resolve()
    actual = Path(actual).resolve()
    output = Path(output).resolve()
    if not reference.is_file() or not actual.is_file():
        raise ValueError("reference and actual must be existing image files")
    if output == reference or output == actual or output in reference.parents or output in actual.parents:
        raise ValueError("output directory must not contain either input image")

    reference_crop = crop_image(reference, reference_box)
    actual_crop = crop_image(actual, actual_box)
    if reference_crop.size != actual_crop.size:
        raise ValueError(f"crop sizes differ: {reference_crop.size} != {actual_crop.size}; resampling is disabled")

    difference = ImageChops.difference(reference_crop, actual_crop)
    changed_mask = ImageChops.lighter(
        ImageChops.lighter(*(
            band.point(lambda value: 255 if value else 0)
            for band in difference.split()[:2]
        )),
        difference.split()[2].point(lambda value: 255 if value else 0),
    )
    changed = changed_mask.histogram()[255]
    channel_means = ImageStat.Stat(difference).mean
    histogram = [band.histogram() for band in difference.split()]
    metrics = {
        "reference": {"path": str(reference), "sha256": sha256(reference), "box": reference_box},
        "actual": {"path": str(actual), "sha256": sha256(actual), "box": actual_box},
        "cropSize": reference_crop.size,
        "meanAbsoluteChannelDifference": sum(channel_means) / len(channel_means),
        "fractionPixelsDifferent": changed / (reference_crop.width * reference_crop.height),
        "maxChannelDifference": max(index for band in histogram for index, count in enumerate(band) if count),
    }

    output.mkdir(parents=True, exist_ok=True)
    reference_crop.save(output / "reference-crop.png")
    actual_crop.save(output / "actual-crop.png")
    Image.blend(reference_crop, actual_crop, 0.5).save(output / "overlay.png")
    difference.save(output / "difference.png")
    side_by_side = Image.new("RGB", (reference_crop.width * 2, reference_crop.height))
    side_by_side.paste(reference_crop, (0, 0))
    side_by_side.paste(actual_crop, (reference_crop.width, 0))
    side_by_side.save(output / "side-by-side.png")
    (output / "metrics.json").write_text(json.dumps(metrics, indent=2) + "\n")
    return metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", required=True, type=Path)
    parser.add_argument("--actual", required=True, type=Path)
    parser.add_argument("--reference-box", required=True, nargs=4, metavar=("X", "Y", "W", "H"))
    parser.add_argument("--actual-box", required=True, nargs=4, metavar=("X", "Y", "W", "H"))
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        metrics = compare_images(
            args.reference, args.actual, parse_box(args.reference_box),
            parse_box(args.actual_box), args.output,
        )
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(json.dumps(metrics, indent=2))


if __name__ == "__main__":
    main()
