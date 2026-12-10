"""Traffic-light state classifier (red / yellow / green / off) trained on BDD100K and ATLAS crops.

The object detector already finds traffic lights (COCO class 9). This small CNN looks at each
light's crop and says which colour is lit, so the risk rules can warn before a red light.

BDD100K alone (US lights) is not enough: with its colours a model called 60 % of German red lights
yellow, because their red looks orange on that camera. ATLAS adds European lights
(red recall on held-out German drives 43 % -> 99.7 %, unchanged on BDD100K).

Steps (crops are cached; rerun ``train`` alone to change the model)::

    uv run --extra export ida-train-lights crops   # BDD100K labels + image zip -> data/datasets/lights
    uv run --extra export ida-train-lights atlas   # ATLAS zip (see arrows.py) -> data/datasets/lights_atlas
    uv run --extra export ida-train-lights train   # -> models/lights + App/IDA/Models/IDALightState.mlpackage

Inputs: ``data/datasets/bdd100k/bdd100k_images_100k.zip`` and the per-image label JSONs under
``data/datasets/bdd100k/data/labels/100k/{train,val}`` (UC Berkeley licence, non-commercial use).
The val labels may instead come from one FiftyOne ``samples.json`` (the ``dgural/bdd100k`` mirror
on Hugging Face) in ``data/datasets/bdd100k/fiftyone-val``; it is used when present.

Crops are square: the box's longer side plus 25 % margin, centred on the box, resized to 32x32.
ATLAS's red+yellow phase counts as red: stay stopped.
BDD's "none" colour (unlit, back-facing or unclear) becomes ``off``, so the app can ignore it.
"""

from __future__ import annotations

import argparse
import io
import json
import random
import shutil
import zipfile
from collections import Counter
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
BDD = REPO_ROOT / "data" / "datasets" / "bdd100k"
CROPS = REPO_ROOT / "data" / "datasets" / "lights"
ATLAS_CROPS = REPO_ROOT / "data" / "datasets" / "lights_atlas"
OUT = REPO_ROOT / "models" / "lights"
APP_MODEL = REPO_ROOT / "App" / "IDA" / "Models" / "IDALightState.mlpackage"
CLASSES = ["red", "yellow", "green", "off"]
COLOUR = {
    "red": "red", "yellow": "yellow", "green": "green", "none": "off",
    "R": "red", "Y": "yellow", "G": "green",
}  # fmt: skip
# The FiftyOne mirror writes R/Y/G and "NA"; NA is also used for non-lights, so it is not mapped.
SIZE = 32
MIN_SIDE = 8  # pixels; smaller lights are unreadable in BDD's 1280x720 frames


def light_boxes(label: dict) -> list[tuple[str, tuple[float, float, float, float]]]:
    """(class, box) for each labelled traffic light in one BDD100K label file."""
    out = []
    for frame in label.get("frames", []):
        for o in frame.get("objects", []):
            if o.get("category") != "traffic light" or "box2d" not in o:
                continue
            colour = COLOUR.get(o.get("attributes", {}).get("trafficLightColor", "none"))
            b = o["box2d"]
            box = (b["x1"], b["y1"], b["x2"], b["y2"])
            if colour and max(box[2] - box[0], box[3] - box[1]) >= MIN_SIDE:
                out.append((colour, box))
    return out


def fiftyone_boxes(sample: dict) -> list[tuple[str, tuple[float, float, float, float]]]:
    """(class, box in pixels) for each traffic light in one FiftyOne sample (normalised x, y, w, h)."""
    meta = sample.get("metadata") or {}
    iw, ih = meta.get("width", 1280), meta.get("height", 720)
    out = []
    for d in (sample.get("detections") or {}).get("detections", []):
        colour = COLOUR.get(d.get("trafficLightColor", "NA"))
        if d.get("label") != "traffic light" or colour is None:
            continue
        x, y, w, h = d["bounding_box"]
        box = (x * iw, y * ih, (x + w) * iw, (y + h) * ih)
        if max(box[2] - box[0], box[3] - box[1]) >= MIN_SIDE:
            out.append((colour, box))
    return out


def label_sources(split: str) -> list[tuple[str, list]]:
    """(image stem, boxes) per labelled image of a split, from whichever label files are present."""
    fiftyone = BDD / "fiftyone-val" / "samples.json"
    if split == "val" and fiftyone.exists():
        samples = json.loads(fiftyone.read_text())["samples"]
        return [(Path(s["filepath"]).stem, fiftyone_boxes(s)) for s in samples]
    files = sorted((BDD / "data" / "labels" / "100k" / split).rglob("*.json"))
    return [(f.stem, light_boxes(json.loads(f.read_text()))) for f in files]


def square_crop(image, box, margin: float = 0.25, size: int = SIZE):
    x1, y1, x2, y2 = box
    side = max(x2 - x1, y2 - y1) * (1 + margin)
    cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
    region = (round(cx - side / 2), round(cy - side / 2), round(cx + side / 2), round(cy + side / 2))
    return image.crop(region).resize((size, size))  # PIL pads outside the image with black


def build_crops(max_off: int) -> None:
    from PIL import Image

    zpath = BDD / "bdd100k_images_100k.zip"
    if not zpath.exists():
        raise SystemExit(f"Need {zpath}; see the module docstring")
    if CROPS.exists():
        shutil.rmtree(CROPS)
    counts: Counter[str] = Counter()
    with zipfile.ZipFile(zpath) as z:
        members = {Path(n).stem: n for n in z.namelist() if n.endswith(".jpg")}
        for split in ("train", "val"):
            files = label_sources(split)
            random.Random(0).shuffle(files)
            for i, (stem, boxes) in enumerate(files):
                member = members.get(stem)
                if not boxes or member is None:
                    continue
                image = Image.open(io.BytesIO(z.read(member))).convert("RGB")
                for j, (cls, box) in enumerate(boxes):
                    if cls == "off" and counts[f"{split}/off"] >= max_off * (1 if split == "train" else 0.15):
                        continue
                    d = CROPS / split / cls
                    d.mkdir(parents=True, exist_ok=True)
                    square_crop(image, box).save(d / f"{stem}_{j}.png")
                    counts[f"{split}/{cls}"] += 1
                if i % 5000 == 0:
                    print(split, i, len(files), dict(counts), flush=True)
    # The FiftyOne val labels have no unlit ("none") lights: hold out 10 % of the train ones.
    if counts["val/off"] == 0 and counts["train/off"] > 0:
        offs = sorted((CROPS / "train" / "off").glob("*.png"))
        (CROPS / "val" / "off").mkdir(parents=True, exist_ok=True)
        for f in offs[::10]:
            f.rename(CROPS / "val" / "off" / f.name)
            counts["train/off"] -= 1
            counts["val/off"] += 1
    print("crops:", dict(counts))


def atlas_state(name: str) -> str:
    """Our class for an ATLAS class name such as ``arrow_left_red_yellow``."""
    return name if name == "off" else "red" if name.endswith("_red_yellow") else name.rsplit("_", 1)[1]


def build_atlas_crops(source: Path) -> None:
    """All ATLAS lights, whatever their arrow, split like the arrow crops (train / dev / val)."""
    from PIL import Image

    from ida_ml.arrows import atlas_images, crop_split

    if ATLAS_CROPS.exists():
        shutil.rmtree(ATLAS_CROPS)
    counts: Counter[str] = Counter()
    with zipfile.ZipFile(source) as z:
        for split, stem, member, rows in atlas_images(z):
            image = None
            for j, (name, x, y, w, h) in enumerate(rows):
                if image is None:
                    image = Image.open(io.BytesIO(z.read(member))).convert("RGB")
                bw, bh, cx, cy = w * image.width, h * image.height, x * image.width, y * image.height
                if max(bw, bh) < MIN_SIDE:
                    continue
                part, cls = crop_split(split, stem), atlas_state(name)
                d = ATLAS_CROPS / part / cls
                d.mkdir(parents=True, exist_ok=True)
                box = (cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2)
                square_crop(image, box).save(d / f"{stem}_{j}_h{round(max(bw, bh))}.png")
                counts[f"{part}/{cls}"] += 1
    print("crops:", dict(sorted(counts.items())))


def report(model_path: Path, atlas_split: str) -> None:
    """The exported model on BDD100K val and held-out ATLAS lights (rows: truth)."""
    import coremltools as ct
    from PIL import Image

    from ida_ml.classifier import classify

    model = ct.models.MLModel(str(model_path))
    result = {}
    for source, root in (("bdd/val", CROPS / "val"), (f"atlas/{atlas_split}", ATLAS_CROPS / atlas_split)):
        print(f"{source:>15} " + " ".join(f"{c:>7}" for c in CLASSES) + "   recall   (p >= 0.6)")
        for truth in CLASSES:
            files = sorted((root / truth).glob("*.png"))
            if not files:
                continue
            answers = [classify(model, Image.open(f).convert("RGB")) for f in files]
            n = Counter(a for a, _ in answers)
            sure = sum(a == truth and p >= 0.6 for a, p in answers) / len(files)
            print(
                f"{truth:>15} "
                + " ".join(f"{n[c]:7d}" for c in CLASSES)
                + f"   {n[truth] / len(files):.3f}    {sure:.3f}"
            )
            result[f"{source}/{truth}"] = {**n, "recall": n[truth] / len(files), "sure_recall": sure}
    model_path.with_suffix(f".report-{atlas_split}.json").write_text(json.dumps(result, indent=2))


def train(epochs: int, out_dir: Path, copy_to_app: bool) -> None:
    from ida_ml.classifier import TrainConfig, train_and_export

    cfg = TrainConfig(
        classes=CLASSES,
        size=SIZE,
        epochs=epochs,
        hflip=True,
        description="Traffic-light state from a square crop: red, yellow, green, off",
        license="Trained on BDD100K (UC Berkeley, non-commercial) and ATLAS (CC BY-NC-SA 4.0)",
    )
    if not ATLAS_CROPS.exists():
        raise SystemExit("Run the atlas step first")
    train_and_export(
        CROPS,
        cfg,
        out_dir / "light-state.mlpackage",
        APP_MODEL if copy_to_app else None,
        more_train=[(ATLAS_CROPS, "train")],
        more_val=[(ATLAS_CROPS, "dev")],
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = parser.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("crops", help="cut light crops from BDD100K")
    c.add_argument("--max-off", type=int, default=20000, help="cap on unlit/unclear training crops")
    sub.add_parser("atlas", help="cut light crops from ATLAS")
    r = sub.add_parser("report", help="test an exported model on BDD100K val and ATLAS")
    r.add_argument("--model", type=Path, default=OUT / "light-state.mlpackage")
    r.add_argument("--split", choices=["val", "dev"], default="val", help="val = ATLAS test split")
    t = sub.add_parser("train", help="train and export the classifier")
    t.add_argument("--epochs", type=int, default=20)
    t.add_argument("--out", type=Path, default=OUT)
    t.add_argument("--no-app", action="store_true")
    args = parser.parse_args()
    if args.cmd == "crops":
        build_crops(args.max_off)
    elif args.cmd == "atlas":
        from ida_ml.arrows import ATLAS_ZIP

        build_atlas_crops(ATLAS_ZIP)
    elif args.cmd == "report":
        report(args.model, args.split)
    else:
        train(args.epochs, args.out, not args.no_app)


if __name__ == "__main__":
    main()
