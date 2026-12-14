"""Brake-lamp classifier (on / off) for the car being followed, trained on our own drives.

The labels come from the drives themselves, no hand labelling:

- **on**: the centre high-mounted brake lamp (the red bar on the boot lid or above the rear window,
  lit only when braking) is clearly lit against the same car's quiet level, in daylight, while the
  car is stopped behind it, slowing, or the gap is closing;
- **off**: the lamp is dark while both cars cruise or the car ahead pulls away; at night also
  steady cruising alone (tail lights on, brake lamps off), so the model sees lit tail lights as off.

Anything else is left out. The model looks at the whole crop, so it can also learn the main brake
lamps (brighter than the tail lights) where the centre lamp is hidden.

Steps::

    uv run --extra video ida-brakelamp crops     # data/anonymized + data/risk -> data/datasets/brakelamp
    uv run --extra video --extra export ida-brakelamp crops --sessions ../data/sessions --blur-plates
    uv run --extra video ida-brakelamp sheet     # random on / off crops -> data/datasets/brakelamp/review.jpg
    uv run --extra export ida-brakelamp train    # -> models/brakelamp + App IDABrakeLamp.mlpackage

Sessions must be anonymised (``ida-anonymize``), or, with ``--blur-plates``, raw sessions are
read and number plates are blurred in each crop instead (the plate model runs on the car region at
full resolution; for cars too big to trust a miss, the usual plate area is blurred anyway). That is
much faster than anonymising whole drives; a 64-pixel crop is too small to show a face. Tracks come
from ``ida-replay risk`` on the raw session (``data/risk/<name>/tracks.jsonl``). Validation holds
out every fourth minute of each drive.
"""

from __future__ import annotations

import argparse
import json
import random
import shutil
from collections import Counter
from pathlib import Path

import numpy as np

from ida_ml.session import load_for_dataset, load_session, read_jsonl

REPO_ROOT = Path(__file__).resolve().parents[3]
SESSIONS = REPO_ROOT / "data" / "anonymized"
RISK = REPO_ROOT / "data" / "risk"
CROPS = REPO_ROOT / "data" / "datasets" / "brakelamp"
OUT = REPO_ROOT / "models" / "brakelamp"
APP_MODEL = REPO_ROOT / "App" / "IDA" / "Models" / "IDABrakeLamp.mlpackage"
CLASSES = ["off", "on"]
VEHICLES = ("car", "truck", "bus")
SIZE = 64
MARGIN = 0.05  # RoadReader's crop margin for this model
RATE = 10.0  # crops a second
MIN_WIDTH = 40  # px of the car's box in the 1920-wide frame
MAX_DISTANCE = 35.0  # m
DAY_EV = 7.5  # scene brightness (EV100, from exposure and ISO) above which it is day, as the app's
# DaylightEstimator.dayAbove; frame brightness was fooled by headlights and street lamps at night
APERTURE = 1.78
RED_BODY = 0.12  # share of strongly red pixels in the whole car crop above which the car is red
LAMP_ON = 0.25  # share of a 2-row red bar above the car's own quiet level
LAMP_OFF = 0.05
PLATE_MODEL = REPO_ROOT / "models" / "plates" / "plate-detector-s.mlpackage"
PLATE_MIN_P = 0.15  # low: a missed plate matters more than a blurred patch
PLATE_BAND_WIDTH = 120  # px: cars at least this wide get the plate area blurred even with no plate found


class PlateBlur:
    """Blurs number plates in a car's region of a frame with the Core ML plate detector."""

    def __init__(self, model: Path = PLATE_MODEL):
        import coremltools as ct

        self.model = ct.models.MLModel(str(model))

    def __call__(self, region: np.ndarray) -> np.ndarray:
        from PIL import Image, ImageFilter

        h, w = region.shape[:2]
        side = max(h, w)
        canvas = Image.new("RGB", (side, side))
        canvas.paste(Image.fromarray(region), (0, 0))
        out = self.model.predict(
            {"image": canvas.resize((640, 640)), "confidenceThreshold": PLATE_MIN_P, "iouThreshold": 0.45}
        )
        boxes = [(cx * side, cy * side, bw * side, bh * side) for cx, cy, bw, bh in out["coordinates"]]
        if not boxes and w >= PLATE_BAND_WIDTH:
            boxes = [(0.5 * w, 0.68 * h, 0.4 * w, 0.22 * h)]  # where plates sit on a car's back
        img = Image.fromarray(region)
        for cx, cy, bw, bh in boxes:
            x0, y0 = int(max(0, cx - 0.6 * bw)), int(max(0, cy - 0.7 * bh))
            x1, y1 = int(min(w, cx + 0.6 * bw)), int(min(h, cy + 0.7 * bh))
            if x1 - x0 < 2 or y1 - y0 < 2:
                continue
            patch = img.crop((x0, y0, x1, y1)).filter(ImageFilter.GaussianBlur(max(3, (y1 - y0) / 2)))
            img.paste(patch, (x0, y0))
        return np.asarray(img)


def red_share(crop: np.ndarray) -> float:
    """Share of strongly red pixels in a car crop: red paint, or lamps lit at night."""
    x = crop.astype(np.float32) / 255
    r, g, b = x[..., 0], x[..., 1], x[..., 2]
    return float(((r > 0.45) & (g < 0.55 * r) & (b < 0.6 * r)).mean())


def scene_ev(frames) -> dict[float, float]:
    """Frame time -> smoothed EV100 from the frames' exposure and ISO (as DaylightEstimator)."""
    out, ev = {}, None
    for t, e, iso in zip(frames["t"], frames.get("exposure_s"), frames.get("iso"), strict=False):
        if e and iso and e > 0 and iso > 0:
            v = float(np.log2(APERTURE * APERTURE / e) - np.log2(iso / 100))
            ev = v if ev is None else ev + 0.015 * (v - ev)  # 0.05 per 1/10 s, here per 1/30 s
        if ev is not None:
            out[round(float(t), 3)] = ev
    return out


def lamp_bar(crop: np.ndarray) -> float:
    """Strongest thin bright-red horizontal bar in the upper centre of a 64x64 car crop (0-1)."""
    x = crop.astype(np.float32) / 255
    r, g, b = x[..., 0], x[..., 1], x[..., 2]
    red = (r > 0.45) & (g < 0.55 * r) & (b < 0.6 * r)
    rows = red[0:36, 20:44].mean(axis=1)
    return float(((rows[:-1] + rows[1:]) / 2).max())


def square_crop(img: np.ndarray, x0: int, y0: int, x1: int, y1: int) -> np.ndarray:
    """The square the app's ``CropClassifier`` reads (side = longer box side x (1 + MARGIN), moved
    inside the image), resized to SIZE."""
    from PIL import Image

    h, w = img.shape[:2]
    side = min(int(max(x1 - x0, y1 - y0) * (1 + MARGIN)), h, w)
    cx, cy = (x0 + x1) // 2, (y0 + y1) // 2
    left = min(max(0, cx - side // 2), w - side)
    top = min(max(0, cy - side // 2), h - side)
    patch = Image.fromarray(img[top : top + side, left : left + side])
    return np.asarray(patch.resize((SIZE, SIZE), Image.BILINEAR))


def lead_boxes(tracks: Path) -> dict[float, dict]:
    """Time -> the followed car (in the path, nearest, detected, < MAX_DISTANCE)."""
    out = {}
    for r in read_jsonl(tracks):
        cars = [
            o
            for o in r.get("obj") or []
            if o.get("path") and o["c"] in VEHICLES and o["d"] < MAX_DISTANCE and not o.get("pred")
        ]
        if cars:
            o = min(cars, key=lambda o: o["d"])
            out[round(r["t"], 3)] = {**o, "ego_v": r.get("v") or 0.0}
    return out


def cut(session_dir: Path, tracks: Path, blur: PlateBlur | None = None) -> list[dict]:
    """Lead-car crops of one session with their motion and lamp score. Without ``blur`` the
    session must be anonymised."""
    from PIL import Image

    session = load_session(session_dir) if blur else load_for_dataset(session_dir)
    leads = lead_boxes(tracks)
    keys = np.array(sorted(leads))
    t0 = float(session.frames["t"].iloc[0])
    evs = scene_ev(session.frames)
    rows, next_t = [], -1.0
    for _, t, img in session.iter_video_frames():
        if t < next_t or not len(keys):
            continue
        j = int(np.searchsorted(keys, t - 0.02))
        if j >= len(keys) or abs(keys[j] - t) > 0.04:
            continue
        next_t = t + 1 / RATE
        o = leads[keys[j]]
        b = o["b"]
        h, w = img.shape[:2]
        x0, x1 = int(b["x"] * w), int((b["x"] + b["w"]) * w)
        y0, y1 = max(0, int(b["y"] * h)), min(h, int((b["y"] + b["h"]) * h))
        if x1 - x0 < MIN_WIDTH or y1 - y0 < MIN_WIDTH // 2 or x0 < 2 or x1 > w - 2:
            continue
        if blur:
            # The square crop around the car, plates blurred, before anything is cut from it.
            side = min(int(max(x1 - x0, y1 - y0) * (1 + MARGIN)) + 4, h, w)
            sx = min(max(0, (x0 + x1) // 2 - side // 2), w - side)
            sy = min(max(0, (y0 + y1) // 2 - side // 2), h - side)
            img = img.copy()
            img[sy : sy + side, sx : sx + side] = blur(img[sy : sy + side, sx : sx + side])
        box_crop = np.asarray(Image.fromarray(img[y0:y1, x0:x1]).resize((SIZE, SIZE), Image.BILINEAR))
        crop = square_crop(img, x0, y0, x1, y1)
        rows.append(
            dict(t=t - t0, id=o["id"], d=o["d"], rate=o.get("v") or 0.0, ego=o["ego_v"],
                 ev=evs.get(round(float(t), 3)), red=red_share(box_crop), bar=lamp_bar(box_crop), crop=crop)
        )  # fmt: skip
    return rows


def label(rows: list[dict]) -> None:
    """Adds ``label`` ('on' / 'off' / None) to each row."""
    if not rows:
        return
    t = np.array([r["t"] for r in rows])
    ego = np.array([r["ego"] for r in rows])
    acc = np.gradient(ego, t + 1e-6 * np.arange(len(t)))
    ids = np.array([r["id"] for r in rows])
    bar = np.array([r["bar"] for r in rows])
    rel = np.full(len(rows), np.nan)
    for tid in np.unique(ids):
        m = ids == tid
        if m.sum() >= 10:
            rel[m] = bar[m] - np.percentile(bar[m], 5)
    for i, r in enumerate(rows):
        day = r["ev"] is not None and r["ev"] > DAY_EV
        closing = r["rate"] < -1.0
        opening = r["rate"] > 1.0
        queued = r["ego"] < 0.3 and r["d"] < 8
        slowing = acc[i] < -1.0 and r["ego"] > 2
        cruising = r["ego"] > 14 and abs(acc[i]) < 0.3 and abs(r["rate"]) < 0.7
        leaving = opening and acc[i] > 0.3
        lab = None
        if day and np.isfinite(rel[i]):
            if r["red"] > RED_BODY + r["bar"] * 0.1:
                lab = None  # a red car: its paint passes for a lit lamp
            elif rel[i] > LAMP_ON and r["bar"] > 0.3 and (queued or slowing or closing):
                lab = "on"
            elif rel[i] < LAMP_OFF and r["bar"] < 0.15 and (cruising or leaving):
                lab = "off"
        elif not day and cruising:
            lab = "off"
        r["label"] = lab


def build_crops(
    sessions: Path, risk: Path, out: Path, blur_plates: bool = False, only: list[str] | None = None
) -> None:
    from PIL import Image

    if out.exists():
        shutil.rmtree(out)
    counts: Counter = Counter()
    blur = PlateBlur() if blur_plates else None
    for sdir in sorted(p for p in sessions.iterdir() if (p / "meta.json").exists()):
        if only and sdir.name not in only:
            continue
        meta = json.loads((sdir / "meta.json").read_text())
        status = meta.get("anonymization", {}).get("status")
        if status == "not_applicable" or (status != "anonymized" and not blur_plates):
            continue  # synthetic sessions have no cars
        tracks = risk / sdir.name / "tracks.jsonl"
        if not tracks.exists():
            print(f"{sdir.name}: no {tracks}, run ida-replay risk first")
            continue
        rows = cut(sdir, tracks, blur)
        label(rows)
        for r in rows:
            if r["label"] is None:
                continue
            split = "val" if int(r["t"] // 60) % 4 == 3 else "train"
            d = out / split / r["label"]
            d.mkdir(parents=True, exist_ok=True)
            Image.fromarray(r["crop"]).save(d / f"{sdir.name}_{r['t']:08.2f}_{r['id']}.png")
            counts[(split, r["label"])] += 1
        print(sdir.name, len(rows), "crops,", Counter(r["label"] for r in rows))
    print(sorted(counts.items()))


def sheet(root: Path, n: int = 48) -> None:
    from PIL import Image

    rnd = random.Random(0)
    rows = []
    for cls in CLASSES:
        files = sorted((root / "train").glob(f"{cls}/*.png")) + sorted((root / "val").glob(f"{cls}/*.png"))
        rows.append(rnd.sample(files, min(n, len(files))))
    cols = 16
    lines = sum((len(r) + cols - 1) // cols for r in rows)
    img = Image.new("RGB", (cols * 98, lines * 98 + 20 * len(rows)), "white")
    y = 0
    for files in rows:
        y += 20
        for k, f in enumerate(files):
            img.paste(Image.open(f).resize((96, 96)), ((k % cols) * 98, y + (k // cols) * 98))
        y += ((len(files) + cols - 1) // cols) * 98
    img.save(root / "review.jpg")
    print(root / "review.jpg", "rows: " + ", ".join(CLASSES))


def train(epochs: int, out_dir: Path, copy_to_app: bool) -> None:
    from ida_ml.classifier import TrainConfig, train_and_export

    cfg = TrainConfig(
        classes=CLASSES,
        size=SIZE,
        epochs=epochs,
        hflip=True,
        width=24,
        description="Brake lamps of the car ahead from its rear crop: off, on",
        license="Trained on the owner's anonymised drives (personal use)",
    )
    train_and_export(CROPS, cfg, out_dir / "brake-lamp.mlpackage", APP_MODEL if copy_to_app else None)


def main() -> None:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = parser.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("crops", help="cut and label lead-car crops")
    c.add_argument("--sessions", type=Path, default=SESSIONS)
    c.add_argument("--risk", type=Path, default=RISK)
    c.add_argument("--only", nargs="*", help="session folder names (default: all)")
    c.add_argument("--blur-plates", action="store_true", help="read raw sessions, blur plates in each crop")
    sub.add_parser("sheet", help="contact sheet of random on / off crops")
    t = sub.add_parser("train", help="train and export the classifier")
    t.add_argument("--epochs", type=int, default=20)
    t.add_argument("--out", type=Path, default=OUT)
    t.add_argument("--no-app", action="store_true")
    args = parser.parse_args()
    if args.cmd == "crops":
        build_crops(args.sessions, args.risk, CROPS, args.blur_plates, args.only)
    elif args.cmd == "sheet":
        sheet(CROPS)
    else:
        train(args.epochs, args.out, not args.no_app)


if __name__ == "__main__":
    main()
