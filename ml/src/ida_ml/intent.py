"""Crossing intent (M4, task 3): will a pedestrian start crossing in front of the car within the next
2 s? Learned from PIE (Rasouli et al. 2019, York University, MIT licence; annotations only, in
``data/datasets/intent/PIE``) with the features our tracker gives at run time, so the model doesn't
depend on the camera:

- ``d``: distance along the road (m), from the box's bottom edge and the camera's height and pitch
- ``ax``: sideways offset from the camera (m, absolute)
- ``inward``: sideways speed towards the middle (m/s, over the last 0.5 s)
- ``closing``: how fast the distance shrinks (m/s, over 0.5 s)
- ``v``: our own speed (m/s, PIE's OBD)

PIE was filmed at 30 frames a second with a calibrated camera (``camera_params``): 1.27 m high,
10 degrees up (``cam_pitch_deg`` -10). Each training sample is one pedestrian frame (every 5th)
that is not crossing yet, with 15 frames of history; the label is 1 when their ``cross``
attribute turns ``crossing`` within the next 60 frames. Sets 01, 02 and 04 train, 05 validates,
03 and 06 test (PIE's own split).

    uv run --extra export ida-intent build     # PIE XML -> data/datasets/intent/samples.npz
    uv run --extra export ida-intent train     # logistic regression + boosted trees, test scores
"""

from __future__ import annotations

import argparse
import json
import math
import xml.etree.ElementTree as ET
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parents[3]
PIE = REPO_ROOT / "data" / "datasets" / "intent" / "PIE"
SAMPLES = REPO_ROOT / "data" / "datasets" / "intent" / "samples.npz"
MODEL = REPO_ROOT / "models" / "intent" / "intent.json"
FEATURES = ["d", "ax", "inward", "closing", "v"]
FPS = 30.0
HISTORY = 15  # frames (0.5 s)
HORIZON = 60  # frames (2 s)
STEP = 5
MAX_DISTANCE = 40.0
SPLITS = {"train": ["set01", "set02", "set04"], "val": ["set05"], "test": ["set03", "set06"]}


def ground(cx: float, ybr: float, k: dict) -> tuple[float, float] | None:
    """Distance along the road and sideways offset (m) of a box's bottom middle, pinhole camera."""
    (fx, _, cx0), (_, fy, cy0), _ = k["K"]
    # PIE's pitch is -10 for a camera looking 10 degrees *up*: the horizon is 177 px below the image
    # centre (pedestrian boxes put it at about row 730 of 1080, an adult's feet 0.75 box-heights below it).
    below = math.atan2(ybr - cy0, fy) + math.radians(k["cam_pitch_deg"])
    if below < math.radians(0.5):
        return None
    d = k["cam_height_mm"] / 1000 / math.tan(below)
    return d, d * (cx - cx0) / fx


def slope(values: np.ndarray) -> float:
    """Least-squares change per second of evenly spaced samples at FPS."""
    t = np.arange(len(values)) / FPS
    return float(np.polyfit(t, values, 1)[0])


def features(ds: np.ndarray, xs: np.ndarray, v: float) -> list[float]:
    """The model's inputs from HISTORY+1 ground positions (oldest first) and our speed."""
    x = xs[-1]
    side = 1.0 if x >= 0 else -1.0
    return [float(ds[-1]), abs(float(x)), -side * slope(xs), -slope(ds), float(v)]


def video_samples(annt: Path, obd: Path, k: dict) -> list[tuple[list[float], int]]:
    speeds = {int(f.get("id")): float(f.get("OBD_speed") or 0) / 3.6 for f in ET.parse(obd).getroot()}
    out = []
    for track in ET.parse(annt).getroot().iter("track"):
        if track.get("label") != "pedestrian":
            continue
        frames = {}
        for b in track.iter("box"):
            a = {x.get("name"): x.text for x in b.iter("attribute")}
            g = ground((float(b.get("xtl")) + float(b.get("xbr"))) / 2, float(b.get("ybr")), k)
            frames[int(b.get("frame"))] = (g, a.get("cross"), a.get("occlusion"))
        if not frames or any(c == "crossing-irrelevant" for _, c, _ in frames.values()):
            continue
        crossing = {f for f, (_, c, _) in frames.items() if c == "crossing"}
        starts = sorted(f for f in crossing if f - 1 not in crossing)
        for f in range(min(frames) + HISTORY, max(frames) + 1, STEP):
            hist = [frames.get(i) for i in range(f - HISTORY, f + 1)]
            if any(h is None or h[0] is None for h in hist):
                continue
            if hist[-1][1] != "not-crossing" or hist[-1][2] == "full":
                continue
            ds = np.array([h[0][0] for h in hist])
            xs = np.array([h[0][1] for h in hist])
            if ds[-1] > MAX_DISTANCE:
                continue
            label = int(any(f < s <= f + HORIZON for s in starts))
            out.append((features(ds, xs, speeds.get(f, 0.0)), label))
    return out


def build(root: Path, out: Path) -> None:
    k = json.loads((root / "camera_params" / "calibration_data.json").read_text())
    ann = root / "annotations" / "unz"
    data: dict[str, list] = {s: [] for s in SPLITS}
    for split, sets in SPLITS.items():
        for st in sets:
            for annt in sorted((ann / "annotations" / st).glob("*_annt.xml")):
                obd = ann / "annotations_vehicle" / st / annt.name.replace("_annt", "_obd")
                data[split] += video_samples(annt, obd, k)
    out.parent.mkdir(parents=True, exist_ok=True)
    arrays = {}
    for split, rows in data.items():
        arrays[f"x_{split}"] = np.array([r[0] for r in rows], dtype=np.float32)
        arrays[f"y_{split}"] = np.array([r[1] for r in rows], dtype=np.int8)
        print(split, len(rows), "samples,", int(arrays[f"y_{split}"].sum()), "start crossing within 2 s")
    np.savez(out, **arrays)


def train(samples: Path, out: Path) -> None:
    from sklearn.ensemble import HistGradientBoostingClassifier
    from sklearn.linear_model import LogisticRegression
    from sklearn.metrics import average_precision_score, roc_auc_score
    from sklearn.preprocessing import StandardScaler

    z = np.load(samples)
    xtr, ytr, xte, yte = z["x_train"], z["y_train"], z["x_test"], z["y_test"]
    xtr = np.concatenate([xtr, z["x_val"]])
    ytr = np.concatenate([ytr, z["y_val"]])
    scaler = StandardScaler().fit(xtr)
    lr = LogisticRegression(max_iter=1000, class_weight="balanced").fit(scaler.transform(xtr), ytr)
    gb = HistGradientBoostingClassifier(max_iter=300, learning_rate=0.05, class_weight="balanced")
    gb.fit(xtr, ytr)
    for name, p in [
        ("logistic", lr.predict_proba(scaler.transform(xte))[:, 1]),
        ("boosted", gb.predict_proba(xte)[:, 1]),
    ]:
        auc, ap = roc_auc_score(yte, p), average_precision_score(yte, p)
        print(f"{name:9} test AUC {auc:.3f}  AP {ap:.3f}  (base rate {yte.mean():.3f})")
    # The logistic model is small enough to carry as numbers (Swift: CrossingIntent).
    w = lr.coef_[0] / scaler.scale_
    b = float(lr.intercept_[0] - (lr.coef_[0] * scaler.mean_ / scaler.scale_).sum())
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps({"features": FEATURES, "weights": [float(x) for x in w], "bias": b}, indent=2))
    print("weights", dict(zip(FEATURES, np.round(w, 3), strict=True)), "bias", round(b, 3), "->", out)


def main() -> None:
    p = argparse.ArgumentParser(prog="ida-intent", description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("build", help="PIE annotations -> samples")
    sub.add_parser("train", help="train and score on PIE's test sets")
    args = p.parse_args()
    if args.cmd == "build":
        build(PIE, SAMPLES)
    else:
        train(SAMPLES, MODEL)


if __name__ == "__main__":
    main()
