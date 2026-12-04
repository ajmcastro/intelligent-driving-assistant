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
STREAMS = ("frames", "location", "motion", "heading", "device", "obd")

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
        file = self.path / f"{name}.jsonl"
        if not file.exists() or file.stat().st_size == 0:
            return pd.DataFrame()
        rows = []
        with file.open() as fh:
            lines = fh.read().splitlines()
        for i, line in enumerate(lines):
            if not line.strip():
                continue
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                if i == len(lines) - 1:  # partial last line after a crash
                    break
                raise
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
