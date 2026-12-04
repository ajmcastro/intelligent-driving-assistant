"""Download a pretrained number-plate detector and export it to Core ML for ``ida-anonymize``.

Default model: ``morsetechlab/yolov11-license-plate-detection`` (YOLO11, AGPL-3.0, acceptable for
this personal, non-commercial project). It is trained on a mixed international dataset; it will be
fine-tuned on Portuguese plates later (docs/05-ml-pipeline.md).

Usage::

    uv sync --extra export
    uv run ida-export-plates                 # small model (s), 640 px
    uv run ida-export-plates --size n        # faster, less accurate

Writes ``models/plates/plate-detector-<size>.mlpackage`` at the repository root.
"""

from __future__ import annotations

import argparse
import shutil
from pathlib import Path

REPO = "morsetechlab/yolov11-license-plate-detection"
REPO_ROOT = Path(__file__).resolve().parents[3]


def export(size: str, imgsz: int, out_dir: Path) -> Path:
    from huggingface_hub import hf_hub_download
    from ultralytics import YOLO

    weights = hf_hub_download(REPO, f"license-plate-finetune-v1{size}.pt")
    model = YOLO(weights)
    # nms=True embeds non-maximum suppression, so Vision returns final boxes
    # (VNRecognizedObjectObservation) directly.
    exported = Path(model.export(format="coreml", nms=True, imgsz=imgsz, half=True))
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / f"plate-detector-{size}.mlpackage"
    if target.exists():
        shutil.rmtree(target)
    shutil.move(str(exported), target)
    (out_dir / f"plate-detector-{size}.source.txt").write_text(
        f"source: https://huggingface.co/{REPO}\nweights: license-plate-finetune-v1{size}.pt\n"
        f"license: AGPL-3.0\nimgsz: {imgsz}\n"
    )
    return target


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--size", choices=["n", "s", "m", "l", "x"], default="s")
    parser.add_argument("--imgsz", type=int, default=640)
    parser.add_argument("--out", type=Path, default=REPO_ROOT / "models" / "plates")
    args = parser.parse_args()
    path = export(args.size, args.imgsz, args.out)
    print(f"Core ML plate detector written to {path}")


if __name__ == "__main__":
    main()
