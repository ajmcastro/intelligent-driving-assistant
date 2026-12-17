import json
from pathlib import Path

import pandas as pd
import pytest

from ida_ml.session import (
    DETECTION_COLUMNS,
    LANE_COLUMNS,
    MARKING_COLUMNS,
    POSE_COLUMNS,
    ROAD_COLUMNS,
    TRACK_COLUMNS,
    NotAnonymizedError,
    list_sessions,
    load_alerts,
    load_detections,
    load_for_dataset,
    load_session,
    load_tracks,
)

REPO_ROOT = Path(__file__).resolve().parents[2]


def write_session(root: Path, status: str = "raw") -> Path:
    folder = root / "2026-12-04T10-00-00_cx5"
    folder.mkdir(parents=True)
    intrinsics = {"fx": 1000, "fy": 1000, "cx": 640, "cy": 360, "width": 1280, "height": 720}
    meta = {
        "session_id": folder.name,
        "format_version": 1,
        "anonymization": {"status": status},
        "synthetic": False,
        "camera": {"intrinsics": intrinsics},
    }
    (folder / "meta.json").write_text(json.dumps(meta))
    frames = [{"i": i, "t": 100 + i / 30} for i in range(90)]
    frames[0]["intrinsics"] = meta["camera"]["intrinsics"]
    (folder / "frames.jsonl").write_text("\n".join(json.dumps(f) for f in frames) + "\n")
    locs = [{"t": 100 + s, "lat": 38.7, "lon": -9.1, "speed": 10.0} for s in range(3)]
    (folder / "location.jsonl").write_text("\n".join(json.dumps(x) for x in locs) + "\n")
    motion = [{"t": 100 + i / 100, "az": 0.0} for i in range(300)]
    # Truncated final line, as left by a crash mid-write.
    (folder / "motion.jsonl").write_text("\n".join(json.dumps(x) for x in motion) + '\n{"t": 10')
    return folder


def test_load_streams(tmp_path: Path) -> None:
    s = load_session(write_session(tmp_path))
    assert len(s.frames) == 90
    assert "intrinsics.fx" in s.frames.columns  # nested intrinsics are flattened
    assert len(s.location) == 3
    assert len(s.motion) == 300  # partial last line ignored
    assert s.heading.empty
    assert s.start_time == pytest.approx(100)
    assert s.with_video_time(s.location)["video_t"].tolist() == pytest.approx([0, 1, 2])


def test_frames_with_sensors_joins_latest_sample(tmp_path: Path) -> None:
    s = load_session(write_session(tmp_path))
    joined = s.frames_with_sensors()
    assert len(joined) == 90
    assert joined["loc_speed"].notna().all()
    assert joined["mot_az"].notna().all()


def test_raw_sessions_are_refused_for_datasets(tmp_path: Path) -> None:
    folder = write_session(tmp_path, status="raw")
    with pytest.raises(NotAnonymizedError):
        load_for_dataset(folder)


def test_anonymized_sessions_are_allowed(tmp_path: Path) -> None:
    folder = write_session(tmp_path, status="anonymized")
    assert load_for_dataset(folder).session_id == folder.name
    assert [x.session_id for x in list_sessions(tmp_path)] == [folder.name]


def test_reads_sessions_written_by_swift() -> None:
    """Cross-language check on demo sessions made with `ida-replay demo` (skipped if none)."""
    sessions = [s for s in list_sessions(REPO_ROOT / "data" / "sessions") if s.is_synthetic]
    if not sessions:
        pytest.skip("no synthetic session; run: Packages/DriveKit/.build/debug/ida-replay demo")
    s = sessions[0]
    assert s.anonymization_status == "not_applicable"
    assert len(s.frames) > 0
    dt = s.frames["t"].diff().dropna()
    assert dt.median() == pytest.approx(1 / 30, rel=1e-3)
    assert {"h_acc", "speed_acc", "course"} <= set(s.location.columns)
    assert {"gx", "gy", "gz", "ax", "ay", "az"} <= set(s.motion.columns)


def test_detections_and_perf(tmp_path: Path) -> None:
    folder = write_session(tmp_path)
    det_rows = [
        {
            "t": 100.0,
            "ms": 9.5,
            "det": [
                {"c": "car", "p": 0.9, "x": 0.4, "y": 0.5, "w": 0.1, "h": 0.08},
                {"c": "person", "p": 0.7, "x": 0.1, "y": 0.4, "w": 0.03, "h": 0.1},
            ],
        },
        {"t": 100.05, "ms": 9.1, "det": []},
    ]
    (folder / "detections.jsonl").write_text("\n".join(json.dumps(r) for r in det_rows) + "\n")
    perf = {
        "t": 101.0,
        "camera_fps": 30,
        "detect_fps": 24.5,
        "infer_ms_p50": 9,
        "infer_ms_p95": 12,
        "latency_ms_p50": 60,
        "latency_ms_p95": 80,
        "skipped": 3,
        "thermal": "nominal",
        "memory_mb": 512.5,
        "memory_available_mb": 1800.0,
    }
    (folder / "perf.jsonl").write_text(json.dumps(perf) + "\n")

    s = load_session(folder)
    d = s.detections
    assert list(d.columns) == DETECTION_COLUMNS
    assert len(d) == 3  # two objects + one empty frame
    assert d["c"].tolist()[:2] == ["car", "person"]
    assert pd.isna(d["c"].iloc[2])
    assert d.groupby("t").size().tolist() == [2, 1]
    assert s.perf["detect_fps"].iloc[0] == 24.5
    assert s.perf["memory_mb"].iloc[0] == 512.5
    assert load_detections(folder).equals(d)


def test_tracks_and_alerts(tmp_path: Path) -> None:
    folder = write_session(tmp_path)
    obj = {
        "id": 1, "c": "car", "d": 20.5, "ds": 1.2, "src": "fused", "x": -0.1, "hw": 0.9,
        "v": -3.0, "a": -1.0, "as": 2.0, "ttc": 6.2, "hdw": 1.3, "path": True, "pred": False,
        "b": {"c": "car", "p": 0.9, "x": 0.45, "y": 0.45, "w": 0.06, "h": 0.09},
    }  # fmt: skip
    rows = [
        {"t": 100.0, "v": 13.9, "yaw": 0.0, "pitch": 0.03, "obj": []},
        {"t": 100.05, "v": 13.9, "yaw": 0.01, "pitch": 0.03, "lead": 1, "obj": [obj]},
    ]
    (folder / "tracks.jsonl").write_text("\n".join(json.dumps(r) for r in rows) + "\n")
    alert = {"t": 100.05, "event": "start", "id": 1, "kind": "fcw", "level": "warning", "obj": 1, "d": 18.6}
    (folder / "alerts.jsonl").write_text(json.dumps(alert) + "\n")

    s = load_session(folder)
    tr = s.tracks
    assert list(tr.columns) == TRACK_COLUMNS
    assert len(tr) == 2
    assert pd.isna(tr["id"].iloc[0])
    row = tr.iloc[1]
    assert row["lead"] and row["c"] == "car" and row["d"] == 20.5 and row["bw"] == 0.06
    assert load_tracks(folder).equals(tr)
    assert s.alerts["level"].tolist() == ["warning"]
    assert load_alerts(folder)["kind"].tolist() == ["fcw"]


def test_road_signs_lights_and_lanes(tmp_path: Path) -> None:
    folder = write_session(tmp_path)
    rows = [
        {"t": 100.0, "i": 0, "ms": 9.5, "signs": [], "lights": [], "lanes": []},
        {"t": 100.02, "i": 9, "signs": [], "lights": [], "lanes": [], "lanes_read": False},
        {
            "t": 100.05, "i": 1, "ms": 12.0, "drivable": 0.93,
            "signs": [
                {"c": "speed_limit_50", "p": 0.97, "pd": 0.8, "x": 0.8, "y": 0.3, "w": 0.03, "h": 0.05}
            ],
            "lights": [
                {"s": "red", "p": 0.9, "x": 0.5, "y": 0.2, "w": 0.01, "h": 0.03, "a": "left", "pa": 0.8},
                {"s": "green", "p": 0.9, "pd": 0.7, "x": 0.6, "y": 0.2, "w": 0.01, "h": 0.03},
            ],
            "lanes": [
                {"pts": [[0.3, 0.95], [0.4, 0.7]], "p": 0.8},
                {"pts": [[0.7, 0.95], [0.6, 0.7]], "p": 0.7},
            ],
            "markings": [
                {"c": "crossing", "p": 0.8, "near": [[0.2, 0.8], [0.8, 0.8]],
                 "far": [[0.3, 0.7], [0.7, 0.7]]},
                {"c": "stop_line", "p": 0.6, "near": [[0.4, 0.9], [0.6, 0.9]]},
            ],
            "poses": [
                {"p": 0.8, "x": 0.1, "y": 0.4, "w": 0.03, "h": 0.15,
                 "j": {"nose": [0.5, 0.08, 0.9], "leftShoulder": [0.7, 0.2, 0.8]}},
            ],
        },
    ]  # fmt: skip
    (folder / "road.jsonl").write_text("\n".join(json.dumps(r) for r in rows) + "\n")

    s = load_session(folder)
    road = s.road
    assert list(road.columns) == ROAD_COLUMNS
    assert len(road) == 5 and road["kind"].iloc[:2].isna().all()
    assert road["kind"].tolist()[2:] == ["sign", "light", "light"]
    assert road["c"].tolist()[2:] == ["speed_limit_50", "red", "green"]
    assert pd.isna(road["pd"].iloc[3]) and road["pd"].iloc[4] == 0.7
    assert pd.isna(road["a"].iloc[2]) and road["a"].iloc[3] == "left" and road["pa"].iloc[3] == 0.8
    lanes = s.lanes
    assert list(lanes.columns) == LANE_COLUMNS
    assert len(lanes) == 3 and lanes["drivable"].iloc[1] == 0.93
    assert lanes["pts"].iloc[2] == [[0.7, 0.95], [0.6, 0.7]]
    marks = s.markings
    assert list(marks.columns) == MARKING_COLUMNS
    assert marks["c"].tolist() == ["crossing", "stop_line"]
    assert marks["far"].iloc[0] == [[0.3, 0.7], [0.7, 0.7]] and marks["far"].iloc[1] is None
    poses = s.poses
    assert list(poses.columns) == POSE_COLUMNS
    assert poses["joint"].tolist() == ["nose", "leftShoulder"] and poses["jx"].iloc[1] == 0.7
    assert (poses["t"] == 100.05).all() and poses["h"].iloc[0] == 0.15
