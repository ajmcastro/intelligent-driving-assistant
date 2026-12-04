"""Download a pretrained YOLO11 (COCO) object detector and export it to Core ML for the app.

The model detects the 80 COCO classes; the app keeps only road-relevant ones (person, bicycle, car,
motorcycle, bus, truck, train, traffic light, stop sign, animals) in ``Perception.ObjectClass``.
Weights come from Ultralytics' GitHub releases (AGPL-3.0, fine for this personal project).

The input is landscape (640x384 by default) because the camera is: a 16:9 frame scaled to fit
wastes much less of a 640x384 input than of a 640x640 one, which is faster on the iPhone.

Usage::

    uv sync --extra export
    uv run ida-export-detector                 # yolo11s, 640x384
    uv run ida-export-detector --size n        # faster, less accurate

Writes ``models/detector/yolo11<size>-coco.mlpackage`` and copies it to
``App/IDA/Models/IDAObjectDetector.mlpackage`` (both git-ignored) so Xcode bundles it.
"""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
APP_MODEL = REPO_ROOT / "App" / "IDA" / "Models" / "IDAObjectDetector.mlpackage"


def export(size: str, width: int, height: int, out_dir: Path, cache: Path) -> Path:
    from ultralytics import YOLO

    cache.mkdir(parents=True, exist_ok=True)
    name = f"yolo11{size}.pt"
    # Ultralytics downloads known weights to the given path if it is missing.
    model = YOLO(str(cache / name))
    # nms=True embeds non-maximum suppression, so Vision returns final, labelled boxes
    # (RecognizedObjectObservation). imgsz is (height, width).
    exported = Path(model.export(format="coreml", nms=True, imgsz=(height, width), half=True))
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / f"yolo11{size}-coco.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    shutil.move(str(exported), target)
    (out_dir / f"yolo11{size}-coco.source.txt").write_text(
        f"source: https://github.com/ultralytics/assets/releases ({name})\n"
        f"license: AGPL-3.0\nclasses: COCO 80\ninput: {width}x{height}\n"
    )
    return target


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--size", choices=["n", "s", "m", "l", "x"], default="s")
    parser.add_argument("--width", type=int, default=640)
    parser.add_argument("--height", type=int, default=384)
    parser.add_argument("--out", type=Path, default=REPO_ROOT / "models" / "detector")
    parser.add_argument("--cache", type=Path, default=REPO_ROOT / "models" / "weights")
    parser.add_argument("--no-app", action="store_true", help="don't copy the model into App/IDA/Models")
    args = parser.parse_args()
    path = export(args.size, args.width, args.height, args.out, args.cache)
    print(f"Core ML detector written to {path}")
    if not args.no_app:
        APP_MODEL.parent.mkdir(parents=True, exist_ok=True)
        if APP_MODEL.exists():
            shutil.rmtree(APP_MODEL)
        shutil.copytree(path, APP_MODEL)
        print(f"Copied to {APP_MODEL}")


if __name__ == "__main__":
    main()
