"""Traffic signs for Portugal: taxonomy, datasets, sign detector and sign-type classifier.

Two models, like lights (detector finds, classifier reads):

1. **Sign detector**: YOLO11s fine-tuned at 1280 px with one class, ``sign``, on the Mapillary
   Traffic Sign Dataset (MTSD, worldwide, incl. Europe) plus BDD100K ``traffic sign`` boxes.
   Signs are small, hence the large input. Exported to ``IDASignDetector.mlpackage``.
2. **Sign classifier**: a small CNN on 48x48 crops that maps a sign to the Portuguese
   classes the app acts on (``SIGN_CLASSES``), or ``other``. Trained on MTSD crops, GTSRB
   (German signs, same Vienna Convention designs as Portugal) and synthetic Portuguese
   artwork rendered here. Exported to ``IDASignClassifier.mlpackage``.

Data (git-ignored, under ``data/datasets``)::

    mtsd/      the user's own download from https://www.mapillary.com/dataset/trafficsign
               (accept the terms there): unzip the fully annotated set and the train/val
               image zips here. Layout is found automatically (annotations/*.json, splits/,
               images/*.jpg anywhere below mtsd/).
    gtsrb/     Hugging Face tanganke/gtsrb (parquet)
    bdd100k/   bdd100k_images_100k.zip + data/labels/100k/{train,val}/**.json

Commands::

    uv run --extra export ida-signs report              # what was found, how labels map
    uv run --extra export ida-signs yolo                # MTSD (+BDD) -> data/datasets/signs_yolo
    uv run --extra export ida-signs train-detector      # long: run in the background
    uv run --extra export ida-signs export-detector     # best.pt -> Core ML, top 1280x480 of the frame
    uv run --extra export ida-signs export-detector --export-height 736 --no-app \
        --out ../models/optimized/full736/IDASignDetector.mlpackage   # whole 16:9 frame (before 16 Dec)
    uv run --extra export ida-signs crops               # MTSD + GTSRB + synthetic -> data/datasets/sign_crops
    uv run --extra export ida-signs train-classifier

Licences: MTSD is CC BY-NC-SA (non-commercial), GTSRB is research use, BDD100K non-commercial,
YOLO11 weights AGPL-3.0: fine for this personal project, never for a product.
"""

from __future__ import annotations

import argparse
import io
import json
import math
import random
import re
import shutil
import zipfile
from collections import Counter
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
DATA = REPO_ROOT / "data" / "datasets"
MTSD = DATA / "mtsd"
GTSRB = DATA / "gtsrb"
BDD = DATA / "bdd100k"
YOLO_DIR = DATA / "signs_yolo"
CROPS = DATA / "sign_crops"
OUT = REPO_ROOT / "models" / "signs"
APP_DETECTOR = REPO_ROOT / "App" / "IDA" / "Models" / "IDASignDetector.mlpackage"
APP_CLASSIFIER = REPO_ROOT / "App" / "IDA" / "Models" / "IDASignClassifier.mlpackage"
CROP_SIZE = 48

SPEEDS = [20, 30, 40, 50, 60, 70, 80, 90, 100, 120]

# The classes the app understands. Keys are shared with Swift (`SignClass` in Perception), so
# change both together. Portuguese codes from the Regulamento de Sinalização do Trânsito.
SIGN_CLASSES: list[str] = [
    *[f"speed_limit_{v}" for v in SPEEDS],  # C13
    "end_speed_limit",  # C20a
    "end_all_restrictions",  # C20d
    "stop",  # B2
    "yield",  # B1
    "no_entry",  # C1
    "no_overtaking",  # C14a
    "end_no_overtaking",  # C20c
    "priority_road",  # B9a
    "end_priority_road",  # B9b
    "roundabout",  # D4 / B7
    "pedestrian_crossing",  # H7 / A16a
    "children",  # A14
    "traffic_signals_ahead",  # A17
    "road_works",  # A23
    "town_entry",  # N1a: white panel with the town name (default limit 50)
    "town_exit",  # N2a: the same panel struck through in red
    "motorway",  # H24: auto-estrada (120)
    "end_motorway",  # H25
    "expressway",  # H26: via reservada a automóveis e motociclos (100)
    "end_expressway",  # H27
    "other",
]


# MTSD labels look like "regulatory--maximum-speed-limit-50--g1": group, name, design variant.
_MTSD_RULES: list[tuple[str, str]] = [
    (r"^regulatory--maximum-speed-limit-(\d+)$", "speed_limit_{0}"),
    (r"^regulatory--end-of-maximum-speed-limit-(\d+)$", "end_speed_limit"),
    (r"^regulatory--end-of-speed-limit-zone$", "end_speed_limit"),
    (r"^regulatory--end-of-prohibition$", "end_all_restrictions"),
    (r"^regulatory--stop$", "stop"),
    (r"^regulatory--yield$", "yield"),
    (r"^regulatory--no-entry$", "no_entry"),
    (r"^regulatory--no-overtaking$", "no_overtaking"),
    (r"^regulatory--end-of-no-overtaking$", "end_no_overtaking"),
    (r"^regulatory--priority-road$", "priority_road"),
    (r"^(regulatory|information)--end-of-priority-road$", "end_priority_road"),
    (r"^(regulatory|warning)--roundabout$", "roundabout"),
    (r"^(information|warning)--pedestrians-crossing$", "pedestrian_crossing"),
    (r"^warning--(children|school-zone)$", "children"),
    (r"^warning--traffic-signals$", "traffic_signals_ahead"),
    (r"^warning--roadworks$", "road_works"),
    (r"^information--end-of-built-up-area$", "town_exit"),
    (r"^information--motorway$", "motorway"),
    (r"^information--end-of-motorway$", "end_motorway"),
    (r"^information--limited-access-road$", "expressway"),
    (r"^information--end-of-limited-access-road$", "end_expressway"),
]


def from_mtsd(label: str) -> str | None:
    """Our class for an MTSD label; ``other`` for real signs we don't use, None for unusable."""
    if label == "other-sign":
        return None  # unidentified by the annotators: fine for the detector, not for the classifier
    name = label.rsplit("--", 1)[0] if re.search(r"--g\d+$", label) else label
    for pattern, target in _MTSD_RULES:
        m = re.match(pattern, name)
        if m:
            cls = target.format(*m.groups())
            return cls if cls in SIGN_CLASSES else "other"
    return "other"


# GTSRB class id -> our class (German designs match Portugal's for these).
GTSRB_MAP: dict[int, str] = {
    0: "speed_limit_20",
    1: "speed_limit_30",
    2: "speed_limit_50",
    3: "speed_limit_60",
    4: "speed_limit_70",
    5: "speed_limit_80",
    6: "end_speed_limit",
    7: "speed_limit_100",
    8: "speed_limit_120",
    9: "no_overtaking",
    12: "priority_road",
    13: "yield",
    14: "stop",
    17: "no_entry",
    26: "traffic_signals_ahead",
    27: "pedestrian_crossing",
    28: "children",
    25: "road_works",
    32: "end_all_restrictions",
    40: "roundabout",
    41: "end_no_overtaking",
}


def from_gtsrb(class_id: int) -> str:
    return GTSRB_MAP.get(class_id, "other")


def speed_of(cls: str) -> int | None:
    m = re.fullmatch(r"speed_limit_(\d+)", cls)
    return int(m.group(1)) if m else None


# MARK: - MTSD files


def find_mtsd(root: Path = MTSD) -> tuple[Path, dict[str, list[str]], dict[str, Path]]:
    """(annotations dir, split -> image keys, image key -> jpg path)."""
    ann_dirs = [p for p in root.rglob("annotations") if p.is_dir() and any(p.glob("*.json"))]
    if not ann_dirs:
        raise SystemExit(
            f"No MTSD annotations under {root}. Download the fully annotated set from "
            "https://www.mapillary.com/dataset/trafficsign and unzip it there."
        )

    # Prefer the fully annotated set: the partially annotated one has unlabelled signs.
    def rank(p: Path) -> tuple[bool, str]:
        return ("fully" not in str(p), str(p))

    ann = min(ann_dirs, key=rank)
    splits: dict[str, list[str]] = {}
    for name in ("train", "val"):
        found = sorted(ann.parent.rglob(f"splits/{name}.txt"))
        found = found or sorted(root.rglob(f"splits/{name}.txt"), key=rank)
        if found:
            splits[name] = found[0].read_text().split()
    images = {p.stem: p for p in root.rglob("*.jpg")}
    return ann, splits, images


def mtsd_objects(ann_file: Path) -> tuple[dict, list[dict]]:
    a = json.loads(ann_file.read_text())
    return a, a.get("objects", [])


# MARK: - Synthetic Portuguese signs


def _font(size: int, rng: random.Random):
    from PIL import ImageFont

    fonts = [
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
        "/System/Library/Fonts/Supplemental/DIN Alternate Bold.ttf",
        "/System/Library/Fonts/Supplemental/Arial Narrow Bold.ttf",
        "/System/Library/Fonts/Supplemental/Verdana Bold.ttf",
    ]
    for f in rng.sample(fonts, len(fonts)):
        if Path(f).exists():
            return ImageFont.truetype(f, size)
    return ImageFont.load_default(size)


RED = (200, 16, 30)
BLUE = (0, 82, 160)

# Names for the rendered town panels (MTSD has no Portuguese ones).
TOWNS = [
    "LISBOA", "PORTO", "BRAGA", "COIMBRA", "AVEIRO", "LEIRIA", "SETÚBAL", "ÉVORA", "FARO", "VISEU",
    "SINTRA", "CASCAIS", "OEIRAS", "AMADORA", "ALMADA", "SEIXAL", "BARREIRO", "MAFRA", "TORRES VEDRAS",
    "ÓBIDOS", "NAZARÉ", "TOMAR", "SANTARÉM", "ABRANTES", "GUARDA", "COVILHÃ", "CASTELO BRANCO",
    "PORTALEGRE", "ELVAS", "BEJA", "SINES", "LAGOS", "PORTIMÃO", "TAVIRA", "LOULÉ", "OLHÃO",
    "VILA REAL", "CHAVES", "BRAGANÇA", "GUIMARÃES", "BARCELOS", "VIANA DO CASTELO", "PONTE DE LIMA",
    "MAIA", "MATOSINHOS", "GAIA", "ESPINHO", "OVAR", "ÍLHAVO", "FIGUEIRA DA FOZ", "POMBAL", "FÁTIMA",
    "ALCOBAÇA", "PENICHE", "ERICEIRA", "PALMELA", "MONTIJO", "ALCOCHETE", "BENAVENTE", "CORUCHE",
    "S. JOÃO DA MADEIRA", "ALDEIA NOVA", "CASAL DO MONTE", "VALE DE CAMBRA", "QUINTA DO ANJO",
]  # fmt: skip


def render_sign(cls: str, rng: random.Random, size: int = 160):
    """Flat artwork of a Portuguese sign on a transparent background, or None if not drawn."""
    from PIL import Image, ImageDraw

    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    c, r = size / 2, size * 0.48
    white = (245, 245, 240, 255)
    black = (20, 20, 20, 255)
    grey = (120, 120, 120, 255)

    def circle(rad, fill):
        d.ellipse([c - rad, c - rad, c + rad, c + rad], fill=fill)

    def text(s, colour, height_frac=0.5):
        font = _font(int(size * height_frac), rng)
        box = d.textbbox((0, 0), s, font=font)
        w, h = box[2] - box[0], box[3] - box[1]
        if w > size * 0.62:  # three digits: narrower
            font = _font(int(size * height_frac * size * 0.62 / w), rng)
            box = d.textbbox((0, 0), s, font=font)
            w, h = box[2] - box[0], box[3] - box[1]
        d.text((c - w / 2 - box[0], c - h / 2 - box[1]), s, font=font, fill=colour)

    def stripes(colour, n=5):
        for k in range(-n // 2, n // 2 + 1):
            o = k * size * 0.07
            d.line(
                [(c - r * 0.7 + o, c + r * 0.7 + o), (c + r * 0.7 + o, c - r * 0.7 + o)], fill=colour, width=3
            )

    speed = speed_of(cls)
    if speed is not None:
        circle(r, RED + (255,))
        circle(r * 0.78, white)
        text(str(speed), black)
    elif cls == "end_speed_limit":
        circle(r, white)
        d.ellipse([c - r, c - r, c + r, c + r], outline=grey, width=2)
        text(str(rng.choice([30, 40, 50, 60, 70, 80, 90])), grey)
        stripes(grey)
    elif cls == "end_all_restrictions":
        circle(r, white)
        d.ellipse([c - r, c - r, c + r, c + r], outline=black, width=2)
        stripes(black, 7)
    elif cls == "no_entry":
        circle(r, RED + (255,))
        d.rectangle([c - r * 0.72, c - r * 0.17, c + r * 0.72, c + r * 0.17], fill=white)
    elif cls == "stop":
        pts = [
            (c + r * math.cos(math.radians(22.5 + 45 * k)), c + r * math.sin(math.radians(22.5 + 45 * k)))
            for k in range(8)
        ]
        d.polygon(pts, fill=white)
        inner = [(c + (x - c) * 0.9, c + (y - c) * 0.9) for x, y in pts]
        d.polygon(inner, fill=RED + (255,))
        text("STOP", white, 0.3)
    elif cls == "yield":
        top = c - r * 0.85
        pts = [(c - r, top), (c + r, top), (c, c + r)]
        d.polygon(pts, fill=RED + (255,))
        inner = [(c - r * 0.68, top + r * 0.19), (c + r * 0.68, top + r * 0.19), (c, c + r * 0.55)]
        d.polygon(inner, fill=white)
    elif cls == "priority_road":
        d.polygon([(c, c - r), (c + r, c), (c, c + r), (c - r, c)], fill=white)
        k = 0.62
        d.polygon([(c, c - r * k), (c + r * k, c), (c, c + r * k), (c - r * k, c)], fill=(250, 190, 0, 255))
        if rng.random() < 0.5:
            d.polygon([(c, c - r), (c + r, c), (c, c + r), (c - r, c)], outline=black, width=2)
    elif cls in ("town_entry", "town_exit"):
        # A wide white panel, black border, town name; the exit one has a red bar across.
        aspect = rng.uniform(2.2, 3.4)
        pw = size * 0.96
        ph = pw / aspect
        x0, y0 = c - pw / 2, c - ph / 2
        d.rectangle([x0, y0, x0 + pw, y0 + ph], fill=white, outline=black, width=max(2, int(ph * 0.07)))
        name = rng.choice(TOWNS)
        font = _font(int(ph * 0.42), rng)
        box = d.textbbox((0, 0), name, font=font)
        if box[2] - box[0] > pw * 0.85:
            font = _font(int(ph * 0.42 * pw * 0.85 / (box[2] - box[0])), rng)
            box = d.textbbox((0, 0), name, font=font)
        tw, th = box[2] - box[0], box[3] - box[1]
        d.text((c - tw / 2 - box[0], c - th / 2 - box[1]), name, font=font, fill=black)
        if cls == "town_exit":
            d.line(
                [(x0 + pw * 0.06, y0 + ph * 0.88), (x0 + pw * 0.94, y0 + ph * 0.12)],
                fill=RED + (255,),
                width=max(3, int(ph * 0.12)),
            )
    elif cls in ("motorway", "end_motorway", "expressway", "end_expressway"):
        # Blue square with a white pictogram: a road under a bridge (motorway) or a car.
        m = size * 0.06
        d.rounded_rectangle([m, m, size - m, size - m], radius=size * 0.08, fill=BLUE + (255,))
        d.rounded_rectangle(
            [m * 1.8, m * 1.8, size - m * 1.8, size - m * 1.8],
            radius=size * 0.06,
            outline=white,
            width=max(2, int(size * 0.02)),
        )
        if cls in ("motorway", "end_motorway"):
            d.rectangle([c - r * 0.6, c - r * 0.42, c + r * 0.6, c - r * 0.3], fill=white)  # bridge deck
            d.polygon(
                [
                    (c - r * 0.12, c - r * 0.2),
                    (c + r * 0.12, c - r * 0.2),
                    (c + r * 0.55, c + r * 0.62),
                    (c - r * 0.55, c + r * 0.62),
                ],
                fill=white,
            )  # road in perspective
            d.line([(c, c - r * 0.15), (c, c + r * 0.6)], fill=BLUE + (255,), width=max(2, int(size * 0.025)))
        else:
            d.rounded_rectangle(
                [c - r * 0.55, c - r * 0.05, c + r * 0.55, c + r * 0.3], radius=size * 0.03, fill=white
            )  # car body
            d.polygon(
                [
                    (c - r * 0.32, c - r * 0.05),
                    (c - r * 0.2, c - r * 0.32),
                    (c + r * 0.2, c - r * 0.32),
                    (c + r * 0.32, c - r * 0.05),
                ],
                fill=white,
            )  # cabin
            for wx in (-0.33, 0.33):
                d.ellipse(
                    [c + r * wx - r * 0.13, c + r * 0.2, c + r * wx + r * 0.13, c + r * 0.46], fill=white
                )
        if cls.startswith("end_"):
            d.line(
                [(m * 1.5, size - m * 1.5), (size - m * 1.5, m * 1.5)],
                fill=RED + (255,),
                width=max(3, int(size * 0.07)),
            )
    elif cls == "end_priority_road":
        d.polygon([(c, c - r), (c + r, c), (c, c + r), (c - r, c)], fill=white)
        k = 0.62
        d.polygon([(c, c - r * k), (c + r * k, c), (c, c + r * k), (c - r * k, c)], fill=(250, 190, 0, 255))
        stripes(black, 5)
    else:
        return None
    return img


def augment_artwork(art, rng: random.Random, out: int = CROP_SIZE):
    """Put sign artwork on a random background with perspective, blur, light and noise."""
    import numpy as np
    from PIL import Image, ImageEnhance, ImageFilter

    size = art.size[0]
    bg_colour = tuple(rng.randint(20, 230) for _ in range(3))
    bg = Image.new("RGB", (size, size), bg_colour)
    noise = np.random.default_rng(rng.randint(0, 2**31)).normal(0, rng.uniform(5, 30), (size, size, 3))
    bg = Image.fromarray(np.clip(np.asarray(bg, dtype=np.float32) + noise, 0, 255).astype(np.uint8))
    # Slight 3D turn: signs are seen from the side of the road.
    w = size
    skew = rng.uniform(-0.18, 0.18) * w
    tilt = rng.uniform(-0.06, 0.06) * w
    quad = (0 + tilt, 0 - skew / 3, 0 - tilt, w + skew / 3, w - tilt, w - skew / 3, w + tilt, 0 + skew / 3)
    art = art.transform((w, w), Image.Transform.QUAD, quad, Image.Resampling.BILINEAR)
    art = art.rotate(rng.uniform(-6, 6), resample=Image.Resampling.BILINEAR)
    scale = rng.uniform(0.72, 0.9)
    s = int(w * scale)
    art = art.resize((s, s))
    ox, oy = (w - s) // 2 + rng.randint(-w // 20, w // 20), (w - s) // 2 + rng.randint(-w // 20, w // 20)
    bg.paste(art, (ox, oy), art)
    img = bg.filter(ImageFilter.GaussianBlur(rng.uniform(0, 2.2)))
    img = ImageEnhance.Brightness(img).enhance(rng.uniform(0.45, 1.3))
    img = ImageEnhance.Color(img).enhance(rng.uniform(0.6, 1.2))
    small = img.resize((rng.randint(14, out), rng.randint(14, out)))  # far signs are tiny
    return small.resize((out, out), Image.Resampling.BILINEAR)


SYNTHETIC_CLASSES = [
    *[f"speed_limit_{v}" for v in SPEEDS],
    "end_speed_limit",
    "end_all_restrictions",
    "no_entry",
    "stop",
    "yield",
    "priority_road",
    "end_priority_road",
    "town_entry",
    "town_exit",
    "motorway",
    "end_motorway",
    "expressway",
    "end_expressway",
]

# Classes with no real examples in MTSD or GTSRB: rendered ones also go to validation, so the
# classifier's metrics say something about them (on artwork, not real photos).
SYNTHETIC_ONLY = ["town_entry"]


# MARK: - Square crops


def square_crop(image, box, margin: float = 0.15, size: int = CROP_SIZE):
    x1, y1, x2, y2 = box
    side = max(x2 - x1, y2 - y1) * (1 + margin)
    cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
    region = (round(cx - side / 2), round(cy - side / 2), round(cx + side / 2), round(cy + side / 2))
    return image.crop(region).resize((size, size))


# MARK: - Commands


def cmd_report(_args) -> None:
    ann, splits, images = find_mtsd()
    print(f"MTSD: {ann}  splits {[(k, len(v)) for k, v in splits.items()]}  images {len(images)}")
    labels: Counter[str] = Counter()
    for f in ann.glob("*.json"):
        for o in mtsd_objects(f)[1]:
            labels[o["label"]] += 1
    mapped: Counter[str] = Counter()
    for label, n in labels.items():
        mapped[from_mtsd(label) or "(unusable)"] += n
    print("\nOur classes from MTSD:")
    for cls in [*SIGN_CLASSES, "(unusable)"]:
        print(f"  {cls:24s} {mapped[cls]}")
    print("\nMost common labels mapped to 'other' (check none of them should be ours):")
    others = [(lab, n) for lab, n in labels.most_common() if from_mtsd(lab) == "other"]
    for lab, n in others[:40]:
        print(f"  {n:6d}  {lab}")


def cmd_yolo(args) -> None:
    """MTSD (+ some BDD100K) as a one-class YOLO dataset. Images are downscaled copies."""
    from PIL import Image

    ann, splits, images = find_mtsd()
    if YOLO_DIR.exists():
        shutil.rmtree(YOLO_DIR)
    counts: Counter[str] = Counter()
    for split, keys in splits.items():
        (YOLO_DIR / "images" / split).mkdir(parents=True)
        (YOLO_DIR / "labels" / split).mkdir(parents=True)
        for i, key in enumerate(keys):
            src = images.get(key)
            f = ann / f"{key}.json"
            if src is None or not f.exists():
                counts["missing"] += 1
                continue
            a, objs = mtsd_objects(f)
            if a.get("ispano"):
                counts["panorama"] += 1
                continue
            w, h = a["width"], a["height"]
            lines = []
            for o in objs:
                b = o["bbox"]
                if b.get("cross_boundary") or o.get("properties", {}).get("dummy"):
                    continue
                x1, y1, x2, y2 = b["xmin"], b["ymin"], b["xmax"], b["ymax"]
                if x2 - x1 < 2 or y2 - y1 < 2:
                    continue
                cx, cy, bw, bh = (x1 + x2) / 2 / w, (y1 + y2) / 2 / h, (x2 - x1) / w, (y2 - y1) / h
                lines.append(f"0 {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}")
            _write_yolo_image(Image.open(src), YOLO_DIR / "images" / split / f"{key}.jpg", args.max_side)
            (YOLO_DIR / "labels" / split / f"{key}.txt").write_text("\n".join(lines))
            counts[f"mtsd/{split}"] += 1
            counts["boxes"] += len(lines)
            if i % 2000 == 0:
                print(split, i, len(keys), dict(counts), flush=True)
    if args.bdd:
        counts.update(_bdd_to_yolo(args.bdd, args.max_side))
    (YOLO_DIR / "signs.yaml").write_text(
        f"path: {YOLO_DIR}\ntrain: images/train\nval: images/val\nnames:\n  0: sign\n"
    )
    print("YOLO dataset:", dict(counts), "->", YOLO_DIR / "signs.yaml")


def _write_yolo_image(img, dst: Path, max_side: int) -> None:
    img = img.convert("RGB")
    if max(img.size) > max_side:
        k = max_side / max(img.size)
        img = img.resize((round(img.size[0] * k), round(img.size[1] * k)))
    img.save(dst, quality=90)


def _bdd_to_yolo(n: int, max_side: int) -> Counter[str]:
    """Add up to n BDD100K training images with their 'traffic sign' boxes (US/Europe mix of
    viewpoints, night and rain, which MTSD has less of)."""
    from PIL import Image

    counts: Counter[str] = Counter()
    zpath = BDD / "bdd100k_images_100k.zip"
    labels = sorted((BDD / "data" / "labels" / "100k" / "train").rglob("*.json"))
    if not zpath.exists() or not labels:
        print("BDD100K not found; skipping")
        return counts
    random.Random(1).shuffle(labels)
    with zipfile.ZipFile(zpath) as z:
        members = {Path(m).stem: m for m in z.namelist() if m.endswith(".jpg") and "/train/" in m}
        for f in labels[:n]:
            member = members.get(f.stem)
            if member is None:
                continue
            boxes = [
                o["box2d"]
                for fr in json.loads(f.read_text()).get("frames", [])
                for o in fr.get("objects", [])
                if o.get("category") == "traffic sign" and "box2d" in o
            ]
            w, h = 1280, 720
            lines = [
                f"0 {(b['x1'] + b['x2']) / 2 / w:.6f} {(b['y1'] + b['y2']) / 2 / h:.6f} "
                f"{(b['x2'] - b['x1']) / w:.6f} {(b['y2'] - b['y1']) / h:.6f}"
                for b in boxes
                if b["x2"] - b["x1"] >= 2 and b["y2"] - b["y1"] >= 2
            ]
            img = Image.open(io.BytesIO(z.read(member)))
            _write_yolo_image(img, YOLO_DIR / "images" / "train" / f"bdd_{f.stem}.jpg", max_side)
            (YOLO_DIR / "labels" / "train" / f"bdd_{f.stem}.txt").write_text("\n".join(lines))
            counts["bdd"] += 1
            counts["boxes"] += len(lines)
    return counts


def cmd_train_detector(args) -> None:
    from ultralytics import YOLO

    data = YOLO_DIR / "signs.yaml"
    if not data.exists():
        raise SystemExit(f"{data} not found; run `ida-signs yolo` first")
    cache = REPO_ROOT / "models" / "weights"
    cache.mkdir(parents=True, exist_ok=True)
    runs = OUT / "runs"
    if args.resume:
        model = YOLO(str(runs / "detector" / "weights" / "last.pt"))
        model.train(resume=True)
    else:
        model = YOLO(str(cache / "yolo11s.pt"))  # COCO weights (AGPL), downloaded on first use
        model.train(
            data=str(data),
            imgsz=args.imgsz,
            epochs=args.epochs,
            batch=args.batch,
            device="mps",
            workers=args.workers,
            project=str(runs),
            name="detector",
            exist_ok=True,
            single_cls=True,
            # Signs are text and arrows: no left/right flips. Mosaic + scale help small objects.
            fliplr=0.0,
            mosaic=1.0,
            close_mosaic=5,
            scale=0.5,
            patience=15,
            plots=True,
        )
    cmd_export_detector(args)


def cmd_export_detector(args) -> None:
    from ultralytics import YOLO

    best = OUT / "runs" / "detector" / "weights" / "best.pt"
    if not best.exists():
        raise SystemExit(f"{best} not found; train first")
    model = YOLO(str(best))
    # Landscape input like the object detector; 1280 wide keeps 20-px signs detectable.
    exported = Path(
        model.export(format="coreml", nms=True, imgsz=(args.export_height, args.imgsz), half=True)
    )
    target = Path(args.out) if args.out else OUT / "sign-detector.mlpackage"
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        shutil.rmtree(target)
    shutil.move(str(exported), target)
    (target.parent / f"{target.stem}.source.txt").write_text(
        "base: yolo11s COCO (AGPL-3.0), fine-tuned on MTSD (CC BY-NC-SA) + BDD100K signs\n"
        f"classes: sign\ninput: {args.imgsz}x{args.export_height}\n"
    )
    print(f"Core ML sign detector written to {target}")
    if not args.no_app:
        if APP_DETECTOR.exists():
            shutil.rmtree(APP_DETECTOR)
        APP_DETECTOR.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(target, APP_DETECTOR)
        print(f"Copied to {APP_DETECTOR}")


def cmd_crops(args) -> None:
    from PIL import Image

    if CROPS.exists():
        shutil.rmtree(CROPS)
    counts: Counter[str] = Counter()

    def save(img, split: str, cls: str, name: str) -> None:
        if cls == "other" and counts[f"{split}/other"] >= args.max_other * (1 if split == "train" else 0.2):
            return
        d = CROPS / split / cls
        d.mkdir(parents=True, exist_ok=True)
        img.save(d / f"{name}.png")
        counts[f"{split}/{cls}"] += 1

    # MTSD crops.
    if any(MTSD.rglob("*.json")):
        ann, splits, images = find_mtsd()
        for split, keys in splits.items():
            for i, key in enumerate(keys):
                src, f = images.get(key), ann / f"{key}.json"
                if src is None or not f.exists():
                    continue
                _, objs = mtsd_objects(f)
                usable = [
                    (o, from_mtsd(o["label"]))
                    for o in objs
                    if not o.get("properties", {}).get("ambiguous") and not o["bbox"].get("cross_boundary")
                ]
                usable = [(o, c) for o, c in usable if c is not None]
                if not usable:
                    continue
                image = Image.open(src).convert("RGB")
                for o, cls in usable:
                    b = o["bbox"]
                    if max(b["xmax"] - b["xmin"], b["ymax"] - b["ymin"]) < 12:
                        continue
                    box = (b["xmin"], b["ymin"], b["xmax"], b["ymax"])
                    save(square_crop(image, box), split, cls, f"mtsd_{o['key']}")
                if i % 2000 == 0:
                    print("mtsd", split, i, len(keys), flush=True)
    else:
        print(f"No MTSD under {MTSD}: classifier will use GTSRB + synthetic only")

    # GTSRB (already cropped around the sign with ~10 % margin).
    import pandas as pd

    for split, pattern in (("train", "train-*.parquet"), ("val", "test-*.parquet")):
        for p in sorted((GTSRB / "data").glob(pattern)):
            df = pd.read_parquet(p)
            for i, row in enumerate(df.itertuples(index=False)):
                img = Image.open(io.BytesIO(row.image["bytes"])).convert("RGB").resize((CROP_SIZE, CROP_SIZE))
                save(img, split, from_gtsrb(int(row.label)), f"gtsrb_{p.stem}_{i}")
        print("gtsrb", split, dict(counts), flush=True)

    # Synthetic Portuguese artwork (train only; validation stays real).
    rng = random.Random(7)
    for cls in SYNTHETIC_CLASSES:
        for k in range(args.synthetic):
            art = render_sign(cls, rng)
            if art is not None:
                save(augment_artwork(art, rng), "train", cls, f"synth_{cls}_{k}")
    vrng = random.Random(11)
    for cls in SYNTHETIC_ONLY:
        for k in range(args.synthetic // 5):
            save(augment_artwork(render_sign(cls, vrng), vrng), "val", cls, f"synth_{cls}_{k}")
    print("crops:", json.dumps(dict(sorted(counts.items())), indent=1))


def cmd_train_classifier(args) -> None:
    from ida_ml.classifier import TrainConfig, train_and_export

    cfg = TrainConfig(
        classes=SIGN_CLASSES,
        size=CROP_SIZE,
        epochs=args.epochs,
        width=32,
        hflip=False,
        description="Portuguese traffic sign type from a square crop (see ida_ml.signs.SIGN_CLASSES)",
        license="Trained on MTSD (CC BY-NC-SA), GTSRB and synthetic artwork; non-commercial",
    )
    train_and_export(CROPS, cfg, OUT / "sign-classifier.mlpackage", None if args.no_app else APP_CLASSIFIER)


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("report", help="summarise MTSD and the label mapping")
    y = sub.add_parser("yolo", help="build the one-class YOLO dataset")
    y.add_argument("--max-side", type=int, default=1600, help="downscale stored images to this long side")
    y.add_argument("--bdd", type=int, default=10000, help="BDD100K images to add (0 = none)")
    for name in ("train-detector", "export-detector"):
        t = sub.add_parser(name)
        t.add_argument("--imgsz", type=int, default=1280)
        t.add_argument("--export-height", type=int, default=480, help="480: top of frame; 736: whole")
        t.add_argument("--epochs", type=int, default=60)
        t.add_argument("--batch", type=int, default=8)
        t.add_argument("--workers", type=int, default=8)
        t.add_argument("--resume", action="store_true")
        t.add_argument("--no-app", action="store_true")
        t.add_argument("--out", help="Core ML package to write (default models/signs/...)")
    c = sub.add_parser("crops", help="classifier crops from MTSD, GTSRB and synthetic artwork")
    c.add_argument("--max-other", type=int, default=30000)
    c.add_argument("--synthetic", type=int, default=600, help="synthetic crops per class")
    tc = sub.add_parser("train-classifier")
    tc.add_argument("--epochs", type=int, default=30)
    tc.add_argument("--no-app", action="store_true")
    args = parser.parse_args()
    {
        "report": cmd_report,
        "yolo": cmd_yolo,
        "train-detector": cmd_train_detector,
        "export-detector": cmd_export_detector,
        "crops": cmd_crops,
        "train-classifier": cmd_train_classifier,
    }[args.cmd](args)


if __name__ == "__main__":
    main()
