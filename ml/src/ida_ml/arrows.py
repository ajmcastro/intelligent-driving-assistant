"""Traffic-light arrow classifier (circle / left / right / straight / combinations) from ATLAS crops.

Runs after the colour model (``lights.py``) on lights big enough to show an arrow, so the red-light
rule can tell a red left arrow from the light for going straight on.

Steps::

    uv run --extra export ida-train-arrows crops    # ATLAS zip -> data/datasets/arrows
    uv run --extra export ida-train-arrows train    # -> models/lights + App IDALightArrow.mlpackage
    uv run --extra export ida-train-arrows report   # exported models on the ATLAS test split, by size

Input: ``data/datasets/atlas/ATLAS_merged.zip``, the split archive from
https://zenodo.org/records/14846709 joined with ``zip -s 0 ATLAS.zip --out ATLAS_merged.zip``
(FZI Karlsruhe, CC BY-NC-SA 4.0, already anonymised). It is read without unpacking.

ATLAS also labels arrows that can't be seen (far lights, labelled from later frames), so small
lights are left out. The size is kept in the crop's file name (``_h<pixels>``) for the report.
"""

from __future__ import annotations

import argparse
import io
import json
import re
import shutil
import zipfile
from collections import Counter, defaultdict
from pathlib import Path, PurePosixPath

from ida_ml.lights import APP_MODEL as COLOUR_MODEL
from ida_ml.lights import OUT, REPO_ROOT, square_crop

ATLAS_ZIP = REPO_ROOT / "data" / "datasets" / "atlas" / "ATLAS_merged.zip"
CROPS = REPO_ROOT / "data" / "datasets" / "arrows"
APP_MODEL = REPO_ROOT / "App" / "IDA" / "Models" / "IDALightArrow.mlpackage"
CLASSES = ["circle", "left", "right", "straight", "straight_left", "straight_right"]
TURN_ONLY = {"left", "right"}
SIZE = 64  # a lamp is about a quarter of the crop's height: 32 px would blur the arrow away
MIN_SIDE = 20  # pixels, longer side of the housing
MIN_ARROW_P = 0.7  # RoadTracker.Config.minArrowP
# Training drives kept out of training (unix seconds), to choose settings on. They hold every class;
# the ATLAS test split, kept for the final numbers, has no straight_left / straight_right.
DEV_DRIVES = [(1721665000, 1721740000), (1722417000, 1722421000)]
STATES = ("red_yellow", "red", "yellow", "green")


def parse_class(name: str) -> tuple[str, str] | None:
    """(arrow, state) of an ATLAS class such as ``arrow_straight_left_red_yellow``; None for ``off``."""
    for state in STATES:
        if name.endswith("_" + state):
            arrow = name.removesuffix("_" + state).removeprefix("arrow_")
            return (arrow, state) if arrow in CLASSES else None
    return None


def parse_names(text: str) -> dict[int, str]:
    """The ``names:`` map of ``ATLAS_classes.yaml``."""
    return {int(k): v for k, v in re.findall(r"^\s+(\d+):\s*(\w+)", text, flags=re.M)}


def crop_split(split: str, stem: str) -> str:
    """``train``, ``dev`` (held-out training drives) or ``val`` (the ATLAS test split)."""
    if split != "train":
        return "val"
    t = re.search(r"_(\d{10})-", stem)
    return "dev" if t and any(a <= int(t[1]) < b for a, b in DEV_DRIVES) else "train"


def atlas_images(z: zipfile.ZipFile):
    """(split, stem, image member, [(class name, x, y, w, h)]) per ATLAS image with labels (normalised)."""
    members = z.namelist()
    names = parse_names(z.read(next(m for m in members if m.endswith("ATLAS_classes.yaml"))).decode())
    # <...>/<split>/<camera>/images/<stem>.jpg
    images = {
        (p.parts[-4], p.parts[-3], p.stem): m
        for m in members
        if (p := PurePosixPath(m)).suffix in {".jpg", ".png"} and p.parts[-2:-1] == ("images",)
    }
    labels = [m for m in members if PurePosixPath(m).parts[-2:-1] == ("labels",) and m.endswith(".txt")]
    for i, m in enumerate(labels):
        if i % 4000 == 0:
            print(f"{i}/{len(labels)} images", flush=True)
        p = PurePosixPath(m)
        split, camera = p.parts[-4], p.parts[-3]
        rows = [line.split()[:5] for line in z.read(m).decode().splitlines() if line.strip()]
        member = images.get((split, camera, p.stem))
        if member is not None and rows:
            yield split, p.stem, member, [(names[int(r[0])], *map(float, r[1:])) for r in rows]


def build_crops(source: Path, min_side: int) -> None:
    from PIL import Image

    if not source.exists():
        raise SystemExit(f"Need {source}; see the module docstring")
    if CROPS.exists():
        shutil.rmtree(CROPS)
    counts: dict[str, Counter[str]] = defaultdict(Counter)
    with zipfile.ZipFile(source) as z:
        for split, stem, member, rows in atlas_images(z):
            part, image = crop_split(split, stem), None
            for j, (name, x, y, w, h) in enumerate(rows):
                cls = parse_class(name)
                if cls is None:
                    continue
                if image is None:
                    image = Image.open(io.BytesIO(z.read(member))).convert("RGB")
                bw, bh, cx, cy = w * image.width, h * image.height, x * image.width, y * image.height
                if max(bw, bh) < min_side:
                    counts[part]["too small"] += 1
                    continue
                d = CROPS / part / cls[0]
                d.mkdir(parents=True, exist_ok=True)
                box = (cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2)
                square_crop(image, box, size=SIZE).save(d / f"{stem}_{j}_{cls[1]}_h{round(max(bw, bh))}.png")
                counts[part][cls[0]] += 1
    print("crops:", {k: dict(v) for k, v in counts.items()})


def train(epochs: int, out_dir: Path, copy_to_app: bool) -> None:
    from ida_ml.classifier import TrainConfig, train_and_export

    cfg = TrainConfig(
        classes=CLASSES,
        size=SIZE,
        epochs=epochs,
        hflip=True,
        flip_pairs={"left": "right", "straight_left": "straight_right"},
        description="Traffic-light arrow from a square crop: " + ", ".join(CLASSES),
        license="Trained on ATLAS (FZI Karlsruhe, CC BY-NC-SA 4.0, non-commercial)",
    )
    app = APP_MODEL if copy_to_app else None
    train_and_export(CROPS, cfg, out_dir / "light-arrow.mlpackage", app, val="dev")


def size_bin(h: int) -> str:
    edges = [20, 28, 40, 60, 100]
    lo = max((e for e in edges if e <= h), default=0)
    hi = next((e for e in edges if e > h), None)
    return f"{lo}-{hi - 1} px" if hi else f"{lo}+ px"


def report(out_dir: Path, split: str) -> None:
    """The exported Core ML models on held-out ATLAS crops, per light size."""
    import coremltools as ct
    from PIL import Image

    from ida_ml.classifier import classify

    arrow_model = ct.models.MLModel(str(out_dir / "light-arrow.mlpackage"))
    colour_model = ct.models.MLModel(str(COLOUR_MODEL)) if COLOUR_MODEL.exists() else None

    stats: dict[str, Counter[str]] = defaultdict(Counter)
    confusion: Counter[tuple[str, str]] = Counter()
    for f in sorted((CROPS / split).glob("*/*.png")):
        truth = f.parent.name
        state, h = re.search(r"_(red_yellow|red|yellow|green)_h(\d+)$", f.stem).groups()
        image = Image.open(f).convert("RGB")
        arrow, p = classify(arrow_model, image)
        for key in (size_bin(int(h)), "all"):
            s = stats[key]
            s["n"] += 1
            s["right"] += arrow == truth
            if p >= MIN_ARROW_P:
                s["sure"] += 1
                s["sure_right"] += arrow == truth
            if truth not in TURN_ONLY:
                s["main"] += 1
                # The dangerous mistake: the light for going straight read as a turn arrow.
                s["hidden"] += p >= MIN_ARROW_P and arrow in TURN_ONLY
        if p >= MIN_ARROW_P:
            confusion[truth, arrow] += 1
        if colour_model is not None:
            colour, _ = classify(colour_model, image.resize((32, 32)))
            for key in (size_bin(int(h)), "all"):
                stats[key]["colour"] += colour == ("red" if state == "red_yellow" else state)
                stats[key]["red"] += state == "red"
                stats[key]["red_right"] += state == "red" and colour == "red"

    rows = {}
    for key, s in sorted(
        stats.items(), key=lambda kv: (kv[0] == "all", int(re.match(r"\d*", kv[0])[0] or 0))
    ):
        rows[key] = {
            "lights": s["n"],
            "arrow_accuracy": s["right"] / s["n"],
            "sure_share": s["sure"] / s["n"],
            "sure_accuracy": s["sure_right"] / max(1, s["sure"]),
            "main_read_as_turn": s["hidden"] / max(1, s["main"]),
            "colour_accuracy": s["colour"] / s["n"],
            "red_recall": s["red_right"] / max(1, s["red"]),
        }
        print(
            f"{key:>10}  "
            + "  ".join(f"{k} {v:.3f}" if k != "lights" else f"{k} {v}" for k, v in rows[key].items())
        )
    print("confident answers (rows: truth, columns: " + ", ".join(CLASSES) + ")")
    for t in CLASSES:
        print(f"{t:>15} " + " ".join(f"{confusion[t, a]:6d}" for a in CLASSES))
    (out_dir / f"light-arrow.report-{split}.json").write_text(json.dumps(rows, indent=2))


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = parser.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("crops", help="cut light crops from ATLAS")
    c.add_argument("--zip", type=Path, default=ATLAS_ZIP)
    c.add_argument("--min-side", type=int, default=MIN_SIDE)
    t = sub.add_parser("train", help="train and export the classifier")
    t.add_argument("--epochs", type=int, default=25)
    t.add_argument("--out", type=Path, default=OUT)
    t.add_argument("--no-app", action="store_true")
    r = sub.add_parser("report", help="test the exported model, by light size")
    r.add_argument("--out", type=Path, default=OUT)
    r.add_argument("--split", choices=["val", "dev"], default="val", help="val = ATLAS test split")
    args = parser.parse_args()
    if args.cmd == "crops":
        build_crops(args.zip, args.min_side)
    elif args.cmd == "train":
        train(args.epochs, args.out, not args.no_app)
    else:
        report(args.out, args.split)


if __name__ == "__main__":
    main()
