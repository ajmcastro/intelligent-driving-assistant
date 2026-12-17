"""Read IDA drive sessions recorded by the iPhone app (format: docs/03-architecture.md §3.4).

All sensor logs are JSON Lines with a ``t`` column: host time in seconds, shared by every stream,
so streams can be joined with ``pandas.merge_asof`` on ``t``.

Only anonymised sessions may feed datasets: use :func:`load_for_dataset`, which refuses raw ones.
"""

from __future__ import annotations

import argparse
import json
from collections.abc import Iterator
from dataclasses import dataclass, field
from functools import cached_property
from pathlib import Path

import numpy as np
import pandas as pd

META = "meta.json"
VIDEO = "video.mov"
STREAMS = (
    "frames",
    "location",
    "motion",
    "heading",
    "device",
    "obd",
    "detections",
    "perf",
    "tracks",
    "alerts",
    "road",
)
# Columns of the one-row-per-object detections table.
DETECTION_COLUMNS = ["t", "i", "ms", "c", "p", "x", "y", "w", "h"]

# Anonymization statuses that are safe to use for datasets.
DATASET_SAFE = {"anonymized", "not_applicable"}


class NotAnonymizedError(RuntimeError):
    """Raised when a raw (non-blurred) session is used where anonymised data is required."""


@dataclass
class Session:
    path: Path
    meta: dict = field(repr=False)

    @property
    def session_id(self) -> str:
        return self.meta["session_id"]

    @property
    def anonymization_status(self) -> str:
        return self.meta.get("anonymization", {}).get("status", "raw")

    @property
    def is_synthetic(self) -> bool:
        return bool(self.meta.get("synthetic", False))

    @property
    def video_path(self) -> Path:
        return self.path / VIDEO

    @property
    def intrinsics(self) -> dict | None:
        return (self.meta.get("camera") or {}).get("intrinsics")

    def stream(self, name: str) -> pd.DataFrame:
        """Load one JSON Lines stream (empty DataFrame if the file is missing)."""
        if name not in STREAMS:
            raise ValueError(f"unknown stream {name!r}; expected one of {STREAMS}")
        rows = read_jsonl(self.path / f"{name}.jsonl")
        if not rows:
            return pd.DataFrame()
        if name == "detections":
            return detections_table(rows)
        if name == "tracks":
            return tracks_table(rows)
        if name == "road":
            return road_table(rows)
        df = pd.json_normalize(rows) if name == "frames" else pd.DataFrame(rows)
        if "t" not in df:
            return df
        df["t"] = df["t"].astype("float64")
        return df.sort_values("t", kind="stable").reset_index(drop=True)

    @cached_property
    def frames(self) -> pd.DataFrame:
        return self.stream("frames")

    @cached_property
    def location(self) -> pd.DataFrame:
        return self.stream("location")

    @cached_property
    def motion(self) -> pd.DataFrame:
        return self.stream("motion")

    @cached_property
    def heading(self) -> pd.DataFrame:
        return self.stream("heading")

    @cached_property
    def device(self) -> pd.DataFrame:
        return self.stream("device")

    @cached_property
    def detections(self) -> pd.DataFrame:
        """Live detections saved while recording: one row per object (see :func:`detections_table`)."""
        return self.stream("detections")

    @cached_property
    def perf(self) -> pd.DataFrame:
        """Perception performance, 1 Hz: fps, model time and latency percentiles, heat, memory (MB)."""
        return self.stream("perf")

    @cached_property
    def tracks(self) -> pd.DataFrame:
        """Tracked objects in metres, one row per object and frame (see :func:`tracks_table`)."""
        return self.stream("tracks")

    @cached_property
    def alerts(self) -> pd.DataFrame:
        """Alert events: ``event`` start/escalate/end, ``kind``, ``level``, ``obj``, ``d``, ``ttc``."""
        return self.stream("alerts")

    @cached_property
    def road(self) -> pd.DataFrame:
        """Signs and traffic lights read from the road (M3), one row per object (see :func:`road_table`)."""
        return self.stream("road")

    @cached_property
    def lanes(self) -> pd.DataFrame:
        """Lane-line polylines and the drivable share, one row per line (see :func:`lanes_table`)."""
        rows = read_jsonl(self.path / "road.jsonl")
        return lanes_table(rows) if rows else pd.DataFrame()

    @cached_property
    def markings(self) -> pd.DataFrame:
        """Zebra crossings and stop lines read from the road, one row each (see :func:`markings_table`)."""
        rows = read_jsonl(self.path / "road.jsonl")
        return markings_table(rows) if rows else pd.DataFrame(columns=MARKING_COLUMNS)

    @cached_property
    def poses(self) -> pd.DataFrame:
        """Body poses of people (M4), one row per joint (see :func:`poses_table`)."""
        rows = read_jsonl(self.path / "road.jsonl")
        return poses_table(rows) if rows else pd.DataFrame(columns=POSE_COLUMNS)

    @property
    def start_time(self) -> float | None:
        return None if self.frames.empty else float(self.frames["t"].iloc[0])

    def with_video_time(self, df: pd.DataFrame) -> pd.DataFrame:
        """Add ``video_t``: seconds since the first video frame."""
        out = df.copy()
        if self.start_time is not None and "t" in out:
            out["video_t"] = out["t"] - self.start_time
        return out

    def frames_with_sensors(self, tolerance: float = 1.5) -> pd.DataFrame:
        """One row per frame with the latest location and motion sample (as-of join on ``t``)."""
        frames = self.frames[["i", "t"]]
        out = frames
        if not self.location.empty:
            out = pd.merge_asof(
                out,
                self.location.add_prefix("loc_").rename(columns={"loc_t": "t"}),
                on="t",
                direction="backward",
                tolerance=tolerance,
            )
        if not self.motion.empty:
            out = pd.merge_asof(
                out,
                self.motion.add_prefix("mot_").rename(columns={"mot_t": "t"}),
                on="t",
                direction="backward",
                tolerance=0.05,
            )
        return out

    def iter_video_frames(self, step: int = 1) -> Iterator[tuple[int, float, np.ndarray]]:
        """Yield ``(frame_index, host_time, rgb_array)``. Needs the ``video`` extra (PyAV)."""
        try:
            import av
        except ImportError as exc:  # pragma: no cover - depends on optional extra
            raise RuntimeError("Install the video extra: uv sync --extra video") from exc
        times = self.frames["t"].to_numpy()
        with av.open(str(self.video_path)) as container:
            for index, frame in enumerate(container.decode(video=0)):
                if index % step:
                    continue
                host = float(times[index]) if index < len(times) else float("nan")
                yield index, host, frame.to_ndarray(format="rgb24")


def read_jsonl(file: Path) -> list[dict]:
    """Rows of a JSON Lines file; a truncated last line (crash mid-write) is ignored."""
    if not file.exists() or file.stat().st_size == 0:
        return []
    rows = []
    lines = file.read_text().splitlines()
    for i, line in enumerate(lines):
        if not line.strip():
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:
            if i == len(lines) - 1:
                break
            raise
    return rows


def detections_table(rows: list[dict]) -> pd.DataFrame:
    """One row per detected object from ``detections.jsonl`` rows.

    Columns: ``t`` (frame host time), ``i`` (frame index, NaN for live runs), ``ms`` (model time),
    ``c`` (class), ``p`` (confidence), ``x, y, w, h`` (box normalised to the image, top-left origin).
    Frames with no objects are kept as one row with ``c`` missing (NaN), so per-frame rates stay right.
    """
    out = []
    for r in rows:
        base = {"t": float(r["t"]), "i": r.get("i"), "ms": r.get("ms")}
        dets = r.get("det") or []
        if not dets:
            out.append({**base, "c": None})
        out.extend({**base, **d} for d in dets)
    df = pd.DataFrame(out, columns=DETECTION_COLUMNS)
    return df.sort_values("t", kind="stable").reset_index(drop=True)


TRACK_COLUMNS = [
    "t", "ego_v", "ego_yaw", "ego_pitch", "lead", "id", "c", "d", "ds", "src", "x", "hw",
    "v", "a", "as", "ttc", "hdw", "path", "pred", "bx", "by", "bw", "bh", "bl", "ts",
    "hm", "ride", "face", "kid", "int",
]  # fmt: skip


def tracks_table(rows: list[dict]) -> pd.DataFrame:
    """One row per tracked object from ``tracks.jsonl`` rows (M2 world model output).

    Ego columns: ``ego_v`` (m/s), ``ego_yaw`` (rad/s, + right), ``ego_pitch`` (rad); ``lead`` is
    True for the vehicle being followed. Object columns: ``id`` (track), ``c`` (class), ``d`` (m,
    forward from the camera), ``ds`` (its 1-sigma), ``src`` (ground/size/fused/predicted), ``x``
    (lateral m, + right), ``hw`` (half width m), ``v`` (range rate m/s, < 0 closing), ``a`` and
    ``as`` (range acceleration and its 1-sigma), ``ttc`` and ``hdw`` (s), ``path`` (in the ego
    path), ``pred`` (predicted, not detected), ``bx, by, bw, bh`` (filtered box, normalised),
    ``bl`` (probability its brake lamps are lit, M4; missing when not read), ``int`` (a person's
    chance of starting to cross in front of us within 2 s, M4 crossing-intent model, logged only).
    Frames with no objects are kept as one row with ``id`` missing.
    """
    out = []
    for r in rows:
        base = {
            "t": float(r["t"]),
            "ego_v": r.get("v"),
            "ego_yaw": r.get("yaw"),
            "ego_pitch": r.get("pitch"),
        }
        objs = r.get("obj") or []
        if not objs:
            out.append({**base, "lead": False})
        for o in objs:
            b = o.get("b") or {}
            row = {k: o.get(k) for k in TRACK_COLUMNS if k in o and k != "b"}
            row.update(bx=b.get("x"), by=b.get("y"), bw=b.get("w"), bh=b.get("h"))
            out.append({**base, **row, "lead": o.get("id") == r.get("lead")})
    df = pd.DataFrame(out, columns=TRACK_COLUMNS)
    return df.sort_values("t", kind="stable").reset_index(drop=True)


ROAD_COLUMNS = ["t", "i", "ms", "kind", "c", "p", "pd", "x", "y", "w", "h", "a", "pa", "l", "r"]
LANE_COLUMNS = ["t", "i", "drivable", "line", "p", "pts"]
MARKING_COLUMNS = ["t", "i", "c", "p", "near", "far"]
POSE_COLUMNS = ["t", "i", "pose", "p", "x", "y", "w", "h", "joint", "jx", "jy", "jc"]


def road_table(rows: list[dict]) -> pd.DataFrame:
    """One row per sign, traffic light, brake-lamp or amber reading from ``road.jsonl`` rows.

    ``kind`` is ``sign``, ``light``, ``lamp`` (brake lamps of a vehicle ahead, M4) or ``signal``
    (share of amber pixels ``l``/``r`` in the left/right of a vehicle box, for turn signals); ``c`` is the
    sign class (``speed_limit_50``, ``stop``…), the light state (red/yellow/green/off) or
    ``brake_lamp``; ``p`` the classifier confidence (for lamps: probability they are lit), ``pd``
    the detector's (NaN for lights in older recordings); ``a`` and ``pa`` a light's arrow
    (circle/left/straight…) and its confidence, missing when it was too small to read. Boxes are
    normalised, top-left origin. Frames with nothing read are kept as one row with ``kind``
    missing, so ``ms`` covers every analysed frame.
    """
    out = []
    for r in rows:
        base = {"t": float(r["t"]), "i": r.get("i"), "ms": r.get("ms")}
        objs = [("sign", o, o.get("c")) for o in r.get("signs") or []]
        objs += [("light", o, o.get("s")) for o in r.get("lights") or []]
        objs += [("lamp", o, "brake_lamp") for o in r.get("lamps") or []]
        objs += [("signal", o, "amber") for o in r.get("signals") or []]
        if not objs:
            out.append(base)
        for kind, o, c in objs:
            box = {k: o.get(k) for k in ("p", "pd", "x", "y", "w", "h", "a", "pa", "l", "r")}
            out.append({**base, "kind": kind, "c": c, **box})
    df = pd.DataFrame(out, columns=ROAD_COLUMNS)
    return df.sort_values("t", kind="stable").reset_index(drop=True)


def poses_table(rows: list[dict]) -> pd.DataFrame:
    """One row per joint of each body pose in ``road.jsonl`` rows (M4, Vision's body-pose request on
    a person's box). ``pose`` numbers the poses within a frame; ``p``, ``x``…``h`` are the pose's
    confidence and the person's box (normalised, top-left origin); ``joint`` is Vision's name
    (``nose``, ``leftShoulder``…, left = the person's own left) and ``jx``/``jy``/``jc`` its position
    relative to the box (0…1, top-left origin) and confidence. Frames without poses are left out."""
    out = []
    for r in rows:
        for n, o in enumerate(r.get("poses") or []):
            base = {
                "t": float(r["t"]),
                "i": r.get("i"),
                "pose": n,
                **{k: o.get(k) for k in ("p", "x", "y", "w", "h")},
            }
            for name, (jx, jy, jc) in (o.get("j") or {}).items():
                out.append({**base, "joint": name, "jx": jx, "jy": jy, "jc": jc})
    df = pd.DataFrame(out, columns=POSE_COLUMNS)
    return df.sort_values(["t", "pose"], kind="stable").reset_index(drop=True)


def lanes_table(rows: list[dict]) -> pd.DataFrame:
    """One row per lane-line polyline from ``road.jsonl`` rows: ``line`` (index in the frame),
    ``p`` (mean probability), ``pts`` (list of normalised ``[x, y]``, near to far), plus the frame's
    ``drivable`` share. Frames without lines are kept with ``line`` missing; frames the lane model
    skipped to save power (``lanes_read`` false) are left out."""
    out = []
    for r in rows:
        if r.get("lanes_read") is False:
            continue
        base = {"t": float(r["t"]), "i": r.get("i"), "drivable": r.get("drivable")}
        lanes = r.get("lanes") or []
        if not lanes:
            out.append(base)
        for k, lane in enumerate(lanes):
            out.append({**base, "line": k, "p": lane.get("p"), "pts": lane.get("pts")})
    df = pd.DataFrame(out, columns=LANE_COLUMNS)
    return df.sort_values("t", kind="stable").reset_index(drop=True)


def markings_table(rows: list[dict]) -> pd.DataFrame:
    """One row per road marking from ``road.jsonl`` rows: ``c`` (``crossing`` or ``stop_line``),
    ``p``, ``near`` and ``far`` edges (two normalised ``[x, y]`` points, left first; ``far`` only for
    crossings). Frames without markings (or written before markings existed) add no rows."""
    out = [
        {"t": float(r["t"]), "i": r.get("i"), "c": m.get("c"), "p": m.get("p"),
         "near": m.get("near"), "far": m.get("far")}
        for r in rows
        for m in r.get("markings") or []
    ]  # fmt: skip
    df = pd.DataFrame(out, columns=MARKING_COLUMNS)
    return df.sort_values("t", kind="stable").reset_index(drop=True)


def load_tracks(path: str | Path) -> pd.DataFrame:
    """Tracks from a ``tracks.jsonl`` file or a folder with one (a session or ``data/risk/<session>``)."""
    p = Path(path)
    if p.is_dir():
        p = p / "tracks.jsonl"
    if not p.exists():
        raise FileNotFoundError(p)
    return tracks_table(read_jsonl(p))


def load_alerts(path: str | Path) -> pd.DataFrame:
    """Alert events from an ``alerts.jsonl`` file or a folder with one."""
    p = Path(path)
    if p.is_dir():
        p = p / "alerts.jsonl"
    if not p.exists():
        raise FileNotFoundError(p)
    return pd.DataFrame(read_jsonl(p))


def load_detections(path: str | Path) -> pd.DataFrame:
    """Detections from a ``detections.jsonl`` file or a folder containing one.

    Works for live runs (inside a session) and for ``ida-replay detect`` output
    (``data/detections/<session>/``).
    """
    p = Path(path)
    if p.is_dir():
        p = p / "detections.jsonl"
    if not p.exists():
        raise FileNotFoundError(p)
    return detections_table(read_jsonl(p))


def load_session(path: str | Path) -> Session:
    path = Path(path)
    meta_file = path / META
    if not meta_file.exists():
        raise FileNotFoundError(f"{path} is not a session folder (no {META})")
    return Session(path=path, meta=json.loads(meta_file.read_text()))


def load_for_dataset(path: str | Path) -> Session:
    """Load a session for dataset building. Refuses sessions whose faces/plates are not blurred."""
    session = load_session(path)
    if session.anonymization_status not in DATASET_SAFE:
        raise NotAnonymizedError(
            f"{session.session_id} is {session.anonymization_status!r}; run ida-anonymize first"
        )
    return session


def list_sessions(root: str | Path) -> list[Session]:
    root = Path(root)
    if not root.exists():
        return []
    sessions = [load_session(p) for p in root.iterdir() if (p / META).exists()]
    return sorted(sessions, key=lambda s: s.path.name, reverse=True)


def main() -> None:
    parser = argparse.ArgumentParser(description="Summarise IDA sessions")
    parser.add_argument("path", help="a session folder or a folder of sessions")
    args = parser.parse_args()
    root = Path(args.path)
    sessions = [load_session(root)] if (root / META).exists() else list_sessions(root)
    for s in sessions:
        frames = s.frames
        fps = (len(frames) - 1) / (frames.t.iloc[-1] - frames.t.iloc[0]) if len(frames) > 1 else 0
        print(
            f"{s.session_id}: {len(frames)} frames ({fps:.1f} fps), {len(s.location)} GPS, "
            f"{len(s.motion)} motion, status={s.anonymization_status}"
            + (" (synthetic)" if s.is_synthetic else "")
        )


if __name__ == "__main__":
    main()
