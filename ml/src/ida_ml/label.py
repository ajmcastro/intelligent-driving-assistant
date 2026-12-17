"""Labelling real drives for ``ida-replay eval``: short clips of moments worth a look, a local page
to answer them, and ``labels.json`` written from the answers.

Moments ("candidates") come from an ``ida-replay risk`` run of the drive (``tracks.jsonl`` and
``alerts.jsonl``; default ``data/risk/<name>``):

- **alert**: every alert the app gave that no label covers yet. Real, false alarm or not sure.
- **pedestrian**: someone on foot beside our path walking towards it, that no alert was about.
  Did they step into our lane in front of us? If so, mark the moment they did.
- **cut_in**: a vehicle beside our path moving towards it, that no alert was about. Did it move
  into our lane in front of us? If so, mark the moment.
- **signal**: a vehicle ahead the app read a blinking turn signal on, or one that changed lanes
  (most do it signalling). Left, right, hazards, none, or can't tell.

Answers become ``labels.json`` expectations (alerts: as in the 12 Dec review; pedestrians:
warn ≥ 1 s before entering; cut-ins: warn before entering) and ``signals`` entries, which
``ida-replay eval`` scores against the tracks. Each written label notes ``[ida-label <set> <n>]``,
so writing again replaces only those.

Steps::

    swift run -c release ida-replay risk <session> --detections <dir> --road <dir>   # in Packages/DriveKit
    uv run --extra video ida-label build <session> [<session> ...] --set 1215   # -> data/review/label/1215
    uv run ida-label serve 1215        # http://127.0.0.1:8765, answers saved to answers.json
    uv run ida-label write 1215        # -> data/sessions/<name>/labels.json
    uv run ida-label tag <session> --tags rain   # conditions for ida-replay report
    uv run --extra video ida-label retime <session>@<event_time> ... --set late   # re-mark label times

``retime`` is for should-warn labels whose time is in doubt (for example set at "old alert + 1 s"): each clip
shows the app's alert now and the label's deadline, and you mark when the event really happened (or the
last moment a warning still helps). ``write`` then replaces just those labels' ``event_time``.

The clips are raw video: they stay in ``data/review`` (git-ignored) and the page is served on
127.0.0.1 only.
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
from collections import Counter, defaultdict
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SESSIONS = REPO_ROOT / "data" / "sessions"
RISK = REPO_ROOT / "data" / "risk"
REVIEW = REPO_ROOT / "data" / "review" / "label"
PAGE = Path(__file__).with_name("label_page.html")

VEHICLES = ("car", "truck", "bus", "motorcycle")
CLIP_W, CLIP_H = 960, 540
BEFORE, AFTER = 6.0, 3.0  # clip around a candidate (s)
ALERT_BEFORE = 8.0
MAX_PER_KIND = 30  # candidates of one kind per drive


def read_jsonl(path: Path) -> list[dict]:
    with open(path) as f:
        return [json.loads(line) for line in f if line.strip()]


# MARK: - Candidates


def inward(o: dict, frame: dict) -> tuple[float, float]:
    """(gap, inward speed): the near side's distance from the middle of our path (m) and how fast
    it comes towards it (m/s), as the risk rules see it (path bent by the yaw rate)."""
    v = max(frame.get("v") or 0.0, 1.0)
    yaw = frame.get("yaw") or 0.0
    d = o["d"]
    centre = (yaw / v) * d * d / 2
    rel = o["x"] - centre
    gap = abs(rel) - o["hw"]
    rate = (o.get("xr") or 0.0) + yaw * d
    return gap, -math.copysign(1.0, rel) * rate


def covered(labels: list[dict], kind: str, t: float) -> bool:
    """A label already says something about an alert of `kind` at video time `t`."""
    for e in labels:
        if kind not in e.get("kinds", []) and e.get("kinds"):
            continue
        lo = e.get("from", -math.inf)
        hi = e.get("to", e.get("event_time", math.inf))
        if lo - 0.5 <= t <= hi + 0.5:
            return True
    return False


def moving_in(
    tracks: list[dict],
    classes: tuple[str, ...],
    *,
    max_d: float,
    gaps: tuple[float, float],
    min_rate: float,
    min_time: float,
    skip: set[int],
    exclude_riders: bool = False,
    same_way: bool = False,
) -> list[dict]:
    """Tracks of `classes` that kept moving towards our path for `min_time` s while `gaps[0]`–`gaps[1]`
    m from its middle, not while we turn (everything sweeps sideways then): one candidate each, at
    the moment that started. `same_way`: only those going our way (not oncoming or parked)."""
    since: dict[int, float] = {}
    out: dict[int, dict] = {}
    for fr in tracks:
        if (fr.get("v") or 0) < 3 or abs(fr.get("yaw") or 0) > 0.06:
            since.clear()
            continue
        seen = set()
        for o in fr["obj"]:
            if o["c"] not in classes or o.get("pred") or o["id"] in skip or o["id"] in out:
                continue
            if exclude_riders and o.get("ride"):
                continue
            # Going our way: closing slower than half our speed.
            if same_way and -o.get("v", 0) > 0.5 * (fr.get("v") or 0):
                continue
            gap, rate = inward(o, fr)
            if o["d"] < max_d and gaps[0] <= gap <= gaps[1] and rate >= min_rate:
                seen.add(o["id"])
                start = since.setdefault(o["id"], fr["t"])
                if fr["t"] - start >= min_time:
                    out[o["id"]] = {
                        "t": start,
                        "obj": o["id"],
                        "d": o["d"],
                        "gap": round(gap, 2),
                        "kid": o.get("kid"),
                    }
        for i in list(since):
            if i not in seen:
                del since[i]
    return sorted(out.values(), key=lambda c: c["t"])


def signal_candidates(tracks: list[dict]) -> list[dict]:
    """Vehicles ahead going our way that the app read a turn signal on (for at least 0.5 s), and
    ones that kept moving sideways at 0.6 m/s or more for 1.5 s (lane changes, mostly signalled)."""
    reported: dict[int, list[tuple[float, str]]] = defaultdict(list)
    since: dict[int, tuple[float, float]] = {}
    moved: dict[int, float] = {}
    for fr in tracks:
        v = fr.get("v") or 0
        yaw = fr.get("yaw") or 0.0
        seen = set()
        for o in fr["obj"]:
            if o["c"] not in VEHICLES or o.get("pred") or o["d"] > 30 or v < 3:
                continue
            if -o.get("v", 0) > 0.5 * v:  # oncoming or parked: not a car we follow
                continue
            if o.get("ts"):
                reported[o["id"]].append((fr["t"], o["ts"]))
            rate = (o.get("xr") or 0.0) + yaw * o["d"]
            if abs(yaw) < 0.04 and abs(rate) >= 0.6 and o["id"] not in moved:
                start, sign = since.get(o["id"], (fr["t"], math.copysign(1, rate)))
                if sign != math.copysign(1, rate):
                    start, sign = fr["t"], math.copysign(1, rate)
                since[o["id"]] = (start, sign)
                seen.add(o["id"])
                if fr["t"] - start >= 1.5:
                    moved[o["id"]] = start + 0.75
        for i in list(since):
            if i not in seen:
                del since[i]
    out = []
    for i, r in reported.items():
        if len(r) >= 10 and r[-1][0] - r[0][0] >= 0.5:
            side = Counter(s for _, s in r).most_common(1)[0][0]
            out.append({"t": r[len(r) // 2][0], "obj": i, "why": f"read as {side}"})
    out += [
        {"t": t, "obj": i, "why": "moving sideways, no signal read"}
        for i, t in moved.items()
        if i not in reported
    ]
    return sorted(out, key=lambda c: c["t"])


def candidates(session: Path, risk: Path) -> list[dict]:
    tracks = read_jsonl(risk / "tracks.jsonl")
    alerts = [a for a in read_jsonl(risk / "alerts.jsonl") if a["event"] == "start"]
    t0 = read_jsonl(session / "frames.jsonl")[0]["t"]
    labels_path = session / "labels.json"
    labels = json.loads(labels_path.read_text())["expectations"] if labels_path.exists() else []
    # Keep earlier hand labels; drop only what this tool wrote, so its moments come up again.
    labels = [e for e in labels if "[ida-label " not in (e.get("note") or "")]

    out: list[dict] = []
    # Alerts starting within a second of each other are one moment.
    group: list[dict] = []
    for a in alerts + [None]:
        if a is not None and group and a["t"] - group[0]["t"] <= 1.0:
            group.append(a)
            continue
        if group:
            rel = group[0]["t"] - t0
            kinds = sorted({g["kind"] for g in group})
            if not all(covered(labels, k, rel) for k in kinds):
                out.append(
                    {
                        "type": "alert",
                        "t": group[0]["t"],
                        "kinds": kinds,
                        "levels": sorted({g["level"] for g in group}),
                        "obj": next((g.get("obj") for g in group if g.get("obj") is not None), None),
                        "d": group[0].get("d"),
                        "ttc": group[0].get("ttc"),
                        "kid": any(g.get("kid") for g in group),
                    }
                )
        group = [a] if a is not None else []
    alerted = {a.get("obj") for a in alerts if a["kind"] in ("pedestrian", "cut_in")}
    peds = moving_in(
        tracks,
        ("person",),
        max_d=35,
        gaps=(0.6, 5.0),
        min_rate=0.6,
        min_time=0.4,
        skip=alerted,
        exclude_riders=True,
    )
    cuts = moving_in(
        tracks, VEHICLES, max_d=30, gaps=(0.3, 2.5), min_rate=0.5, min_time=0.7, skip=alerted, same_way=True
    )
    out += [{"type": "pedestrian", **c} for c in peds[:MAX_PER_KIND]]
    out += [{"type": "cut_in", **c} for c in cuts[:MAX_PER_KIND]]
    out += [{"type": "signal", **c} for c in signal_candidates(tracks)[:MAX_PER_KIND]]
    for c in out:
        c["video_s"] = round(c["t"] - t0, 2)
    return sorted(out, key=lambda c: c["t"])


# MARK: - Clips


def boxes_of(tracks: list[dict], obj: int | None, t_from: float, t_to: float) -> list[tuple[float, dict]]:
    if obj is None:
        return []
    return [
        (fr["t"], o["b"]) for fr in tracks if t_from <= fr["t"] <= t_to for o in fr["obj"] if o["id"] == obj
    ]


def cut_clips(session: Path, risk: Path, cands: list[dict], out_dir: Path, prefix: str) -> None:
    """One H.264 clip per candidate, the object boxed: yellow, red from the moment (alert start)."""
    import av  # noqa: PLC0415 (the video extra)
    import numpy as np  # noqa: PLC0415

    tracks = read_jsonl(risk / "tracks.jsonl")
    t0 = read_jsonl(session / "frames.jsonl")[0]["t"]
    out_dir.mkdir(parents=True, exist_ok=True)
    src = av.open(str(session / "video.mov"))
    stream = src.streams.video[0]
    for c in cands:
        before = ALERT_BEFORE if c["type"] == "alert" else BEFORE
        start, end = c["t"] - before, c["t"] + AFTER
        if "span" in c:  # retime: the whole stretch from before the label to after the alert
            start, end = c["span"]
        c["clip_start"] = round(start - t0, 3)
        c["clip_len"] = round(end - start, 3)
        name = f"{prefix}_{c['n']:03d}.mp4"
        c["clip"] = f"clips/{name}"
        boxes = boxes_of(tracks, c.get("obj"), start - 0.5, end + 0.5)
        times = np.array([b[0] for b in boxes])
        dst = av.open(str(out_dir / name), "w")
        enc = dst.add_stream("libx264", rate=30)
        enc.width, enc.height, enc.pix_fmt = CLIP_W, CLIP_H, "yuv420p"
        enc.options = {"crf": "26", "preset": "veryfast"}
        src.seek(int(max(0.0, start - t0 - 2) / stream.time_base), stream=stream)
        for f in src.decode(stream):
            host = t0 + float(f.time)
            if host < start:
                continue
            if host > end:
                break
            img = f.reformat(width=CLIP_W, height=CLIP_H, format="rgb24").to_ndarray()
            if len(times):
                k = int(np.abs(times - host).argmin())
                if abs(times[k] - host) < 0.2:
                    b = boxes[k][1]
                    colour = (255, 70, 60) if host >= c["t"] else (255, 220, 40)
                    x0, y0 = int(b["x"] * CLIP_W), int(b["y"] * CLIP_H)
                    x1, y1 = int((b["x"] + b["w"]) * CLIP_W), int((b["y"] + b["h"]) * CLIP_H)
                    x0, y0, x1, y1 = (
                        max(0, x0 - 2),
                        max(0, y0 - 2),
                        min(CLIP_W - 1, x1 + 2),
                        min(CLIP_H - 1, y1 + 2),
                    )
                    img[y0 : y0 + 3, x0:x1] = colour
                    img[max(y0, y1 - 2) : y1 + 1, x0:x1] = colour
                    img[y0:y1, x0 : x0 + 3] = colour
                    img[y0:y1, max(x0, x1 - 2) : x1 + 1] = colour
            for p in enc.encode(av.VideoFrame.from_ndarray(img, format="rgb24")):
                dst.mux(p)
        for p in enc.encode():
            dst.mux(p)
        dst.close()
        # The box at the moment, for signal labels.
        if len(times):
            c["box"] = boxes[int(np.abs(times - c["t"]).argmin())][1]
    src.close()


# MARK: - Commands


def build(args: argparse.Namespace) -> None:
    out_dir = REVIEW / args.set
    events_path = out_dir / "events.json"
    events = json.loads(events_path.read_text()) if events_path.exists() else []
    done = {e["drive"] for e in events}
    for s in args.sessions:
        session = Path(s)
        if not session.exists():
            session = SESSIONS / s
        name = session.name
        if name in done and not args.again:
            print(f"{name}: already in set {args.set} (--again to redo)")
            continue
        events = [e for e in events if e["drive"] != name]
        risk = Path(args.risk) if args.risk else RISK / name
        if (risk / name / "tracks.jsonl").exists():  # a folder of risk runs
            risk = risk / name
        if not (risk / "tracks.jsonl").exists():
            raise SystemExit(
                f"No tracks in {risk}. In Packages/DriveKit run:\n  swift run -c release ida-replay risk "
                f"{session} --detections ../../data/detections/{name} --road ../../data/detections/{name}"
            )
        cands = candidates(session, risk)
        first = max((e["n"] for e in events), default=0) + 1
        for i, c in enumerate(cands):
            c["n"], c["drive"] = first + i, name
        print(
            f"{name}: "
            + ", ".join(f"{n} {k}" for k, n in Counter(c["type"] for c in cands).items())
            + " — cutting clips"
        )
        cut_clips(session, risk, cands, out_dir / "clips", name[:16])
        events += cands
    out_dir.mkdir(parents=True, exist_ok=True)
    events_path.write_text(json.dumps(sorted(events, key=lambda e: (e["drive"], e["t"])), indent=1))
    shutil.copy(PAGE, out_dir / "index.html")
    print(f"{len(events)} moments in {out_dir}. Next: uv run ida-label serve {args.set}")


def label_at(labels: list[dict], event_time: float) -> dict | None:
    """The should-warn label with this event time (to within 0.06 s)."""
    for e in labels:
        if e.get("should_warn") and abs(e.get("event_time", -1e9) - event_time) < 0.06:
            return e
    return None


def retime(args: argparse.Namespace) -> None:
    out_dir = REVIEW / args.set
    events_path = out_dir / "events.json"
    if events_path.exists() and not args.again:
        raise SystemExit(f"{out_dir} exists (--again to rebuild it; answers.json is kept)")
    by_drive: dict[str, list[float]] = defaultdict(list)
    for item in args.labels:
        drive, _, at = item.partition("@")
        by_drive[drive].append(float(at))
    events: list[dict] = []
    for drive, times in by_drive.items():
        session = SESSIONS / drive
        risk = Path(args.risk) if args.risk else RISK / drive
        if (risk / drive / "alerts.jsonl").exists():
            risk = risk / drive
        t0 = read_jsonl(session / "frames.jsonl")[0]["t"]
        labels = json.loads((session / "labels.json").read_text())["expectations"]
        alerts = [a for a in read_jsonl(risk / "alerts.jsonl") if a["event"] == "start"]
        cands = []
        for at in times:
            lab = label_at(labels, at)
            if lab is None:
                raise SystemExit(f"{drive}: no should-warn label at {at} s")
            lo = t0 + lab.get("from", at - 10)
            hits = [a for a in alerts if a["kind"] in lab["kinds"] and a["t"] >= lo]
            alert = min(hits, key=lambda a: abs(a["t"] - (t0 + at)), default=None)
            moment = alert["t"] if alert else t0 + at
            first = min(moment, t0 + at)
            cands.append(
                {
                    "type": "timing",
                    "t": moment,
                    "span": [first - ALERT_BEFORE, max(moment, t0 + at) + AFTER],
                    "kinds": lab["kinds"],
                    "levels": [alert["level"]] if alert else [],
                    "obj": alert.get("obj") if alert else None,
                    "d": alert.get("d") if alert else None,
                    "alert_s": round(alert["t"] - t0, 2) if alert else None,
                    "label_s": at,
                    "lead": lab.get("lead", 0),
                    "label_note": lab.get("note", ""),
                }
            )
        first_n = len(events) + 1
        for i, c in enumerate(sorted(cands, key=lambda c: c["t"])):
            c["n"], c["drive"] = first_n + i, drive
            c["video_s"] = round(c["t"] - t0, 2)
        print(f"{drive}: {len(cands)} labels — cutting clips")
        cut_clips(session, risk, cands, out_dir / "clips", drive[:16])
        for c in cands:
            c.pop("span")
        events += cands
    out_dir.mkdir(parents=True, exist_ok=True)
    events_path.write_text(json.dumps(sorted(events, key=lambda e: (e["drive"], e["t"])), indent=1))
    shutil.copy(PAGE, out_dir / "index.html")
    print(f"{len(events)} labels in {out_dir}. Next: uv run ida-label serve {args.set}")


def serve(args: argparse.Namespace) -> None:
    root = REVIEW / args.set
    answers = root / "answers.json"

    class Handler(SimpleHTTPRequestHandler):
        def __init__(self, *a, **k):
            super().__init__(*a, directory=str(root), **k)

        def do_POST(self):  # noqa: N802 (http.server's name)
            if self.path != "/answers":
                self.send_error(404)
                return
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            json.loads(body)  # only valid JSON is written
            answers.write_bytes(body)
            self.send_response(204)
            self.end_headers()

        def end_headers(self):
            self.send_header("Cache-Control", "no-store")
            super().end_headers()

        def log_message(self, *a):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"http://127.0.0.1:{args.port}  (Ctrl-C to stop; answers -> {answers})")
    server.serve_forever()


def expectations(e: dict, a: dict, tag: str) -> list[dict]:
    """labels.json expectations for one answered moment (times from the start of the video)."""
    note = (a.get("note") or "").strip()
    rel = e["video_s"]
    mark = a.get("mark")  # video seconds of the entry, for pedestrians and cut-ins
    if e["type"] == "alert":
        if a["a"] == "real":
            return [
                {
                    "should_warn": True,
                    "kinds": e["kinds"],
                    "event_time": round(rel + 1, 2),
                    "from": round(rel - 10, 2),
                    "lead": 0,
                    "note": f"Real: keep it (at most 1 s later). {note} {tag}".replace("  ", " "),
                }
            ]
        if a["a"] == "false":
            return [
                {
                    "should_warn": False,
                    "kinds": e["kinds"],
                    "from": round(rel - 1.5, 2),
                    "to": round(rel + 1.5, 2),
                    "lead": 0,
                    "note": f"False alarm. {note} {tag}".replace("  ", " "),
                }
            ]
        return []
    if e["type"] in ("pedestrian", "cut_in"):
        kind = e["type"]
        who = "Vehicle" if kind == "cut_in" else "Child" if e.get("kid") else "Person"
        if a["a"] == "yes" and mark is not None:
            # Pedestrians: the M4 check wants the warning ≥ 1 s before they enter the lane.
            return [
                {
                    "should_warn": True,
                    "kinds": [kind],
                    "event_time": round(mark, 2),
                    "from": round(mark - 8, 2),
                    "lead": 1.0 if kind == "pedestrian" else 0,
                    "note": f"{who} enters our lane. {note} {tag}".replace("  ", " "),
                }
            ]
        if a["a"] == "no":
            return [
                {
                    "should_warn": False,
                    "kinds": [kind],
                    "from": round(rel - 1, 2),
                    "to": round(rel + AFTER + 1, 2),
                    "lead": 0,
                    "note": f"Stayed out of our lane. {note} {tag}".replace("  ", " "),
                }
            ]
    return []


def write(args: argparse.Namespace) -> None:
    root = REVIEW / args.set
    events = json.loads((root / "events.json").read_text())
    answers = json.loads((root / "answers.json").read_text()) if (root / "answers.json").exists() else {}
    by_drive: dict[str, list[dict]] = defaultdict(list)
    for e in events:
        by_drive[e["drive"]].append(e)
    for drive, evs in by_drive.items():
        path = SESSIONS / drive / "labels.json"
        labels = json.loads(path.read_text()) if path.exists() else {"expectations": []}
        mine = f"[ida-label {args.set} "
        before = len(labels["expectations"]) + len(labels.get("signals", []))
        if not any(e["type"] == "timing" for e in evs):  # a retime set edits labels, never drops them
            labels["expectations"] = [x for x in labels["expectations"] if mine not in (x.get("note") or "")]
        signals = [x for x in labels.get("signals", []) if mine not in (x.get("note") or "")]
        removed = before - len(labels["expectations"]) - len(signals)
        added = Counter()
        for e in evs:
            a = answers.get(e["clip"])
            if not a or not a.get("a"):
                continue
            tag = f"{mine}{e['n']}]"
            if e["type"] == "timing":
                if a["a"] != "marked" or a.get("mark") is None:
                    continue
                lab = next(
                    (x for x in labels["expectations"] if tag in (x.get("note") or "")), None
                ) or label_at(labels["expectations"], e["label_s"])
                if lab is None:
                    continue
                note = (a.get("note") or "").strip()
                lab["event_time"] = round(a["mark"], 2)
                lab["from"] = round(min(lab.get("from", a["mark"] - 10), a["mark"] - 8), 2)
                was = f"Retimed from {e['label_s']} s."
                lab["note"] = f"{e['label_note']} {was} {note} {tag}".replace("  ", " ")
                added["timing"] += 1
                continue
            new = expectations(e, a, tag)
            labels["expectations"] += new
            added[e["type"]] += len(new)
            if e["type"] == "signal" and a["a"] in ("left", "right", "hazard", "none") and e.get("box"):
                rel = e["video_s"]
                signals.append(
                    {
                        "t": rel,
                        "box": {k: round(e["box"][k], 4) for k in ("x", "y", "w", "h")},
                        "side": a["a"],
                        "from": round(rel - 1.5, 2),
                        "to": round(rel + 1.5, 2),
                        "note": f"{(a.get('note') or '').strip()} {tag}".strip(),
                    }
                )
                added["signal"] += 1
        if not added and not removed:
            continue
        labels["signals"] = signals
        if not signals:
            labels.pop("signals")
        if path.exists() and not path.with_suffix(".json.bak").exists():
            shutil.copy(path, path.with_suffix(".json.bak"))  # the labels as they were before ida-label
        path.write_text(json.dumps(labels, indent=2, sort_keys=True) + "\n")
        print(
            f"{drive}: "
            + (", ".join(f"{n} {k}" for k, n in added.items()) or "nothing answered")
            + f" -> {path}"
        )


def tag(args: argparse.Namespace) -> None:
    """Conditions the sensors can't tell (rain, fog, glare…) -> ``tags`` in labels.json, for the
    evaluation report's breakdown (``ida-replay report``). Day/night and speed come from the drive."""
    for name in args.sessions:
        folder = Path(name) if Path(name).is_dir() else SESSIONS / name
        path = folder / "labels.json"
        labels = json.loads(path.read_text()) if path.exists() else {"expectations": []}
        tags = set(labels.get("tags", []))
        tags = tags - set(args.tags) if args.remove else tags | set(args.tags)
        if tags:
            labels["tags"] = sorted(tags)
        else:
            labels.pop("tags", None)
        path.write_text(json.dumps(labels, indent=2, sort_keys=True) + "\n")
        print(f"{folder.name}: tags {', '.join(sorted(tags)) or 'none'}")


def main() -> None:
    p = argparse.ArgumentParser(prog="ida-label", description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="find moments in drives and cut clips")
    b.add_argument("sessions", nargs="+", help="session folders or names in data/sessions")
    b.add_argument("--set", required=True, help="name of the review set (folder in data/review/label)")
    b.add_argument(
        "--risk", help="ida-replay risk output, or a folder of them by session name (default data/risk)"
    )
    b.add_argument("--again", action="store_true", help="redo drives already in the set")
    s = sub.add_parser("serve", help="the answering page on 127.0.0.1")
    s.add_argument("set")
    s.add_argument("--port", type=int, default=8765)
    w = sub.add_parser("write", help="answers -> labels.json in each session")
    w.add_argument("set")
    r = sub.add_parser("retime", help="clips to re-mark when labelled events happened")
    r.add_argument("labels", nargs="+", help="<session name>@<event_time of the label, video seconds>")
    r.add_argument("--set", required=True, help="name of the review set (folder in data/review/label)")
    r.add_argument("--risk", help="ida-replay risk output, or a folder of them by session name")
    r.add_argument("--again", action="store_true", help="rebuild the set's clips")
    t = sub.add_parser("tag", help="conditions for the evaluation report: rain, fog, glare…")
    t.add_argument("sessions", nargs="+", help="session folders or names in data/sessions")
    t.add_argument("--tags", nargs="+", required=True)
    t.add_argument("--remove", action="store_true")
    args = p.parse_args()
    {"build": build, "retime": retime, "serve": serve, "write": write, "tag": tag}[args.cmd](args)


if __name__ == "__main__":
    main()
