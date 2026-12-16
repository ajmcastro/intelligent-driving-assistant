"""ida-label: candidates from tracks and alerts, and answers written to labels.json."""

import argparse
import json

from ida_ml import label as lab


def write_jsonl(path, rows):
    path.write_text("".join(json.dumps(r) + "\n" for r in rows))


def obj(i, c, d, x, xr=0.0, v=0.0, hw=0.3, ts=None, b=None):
    o = {
        "id": i,
        "c": c,
        "d": d,
        "x": x,
        "xr": xr,
        "v": v,
        "hw": hw,
        "b": b or {"x": 0.5, "y": 0.5, "w": 0.1, "h": 0.1},
    }
    if ts:
        o["ts"] = ts
    return o


def drive(tmp_path, *, alerts=(), labels=None):
    """10 s at 10 m/s: a person walking in from the right, a car ahead blinking left, a parked car."""
    session, risk = tmp_path / "sessions" / "2026-12-20T10-00-00_cx5", tmp_path / "risk"
    session.mkdir(parents=True)
    risk.mkdir()
    write_jsonl(session / "frames.jsonl", [{"t": 1000.0}])
    frames = []
    for k in range(100):
        t = 1000 + k * 0.1
        frames.append(
            {
                "t": t,
                "v": 10,
                "yaw": 0,
                "obj": [
                    obj(
                        1, "person", 30 - k * 0.2, 4.0 - k * 0.02, xr=-1.0, v=-10
                    ),  # walking towards the path
                    obj(2, "car", 15, 0.0, v=0, hw=0.9, ts="left" if 30 <= k < 60 else None),
                    obj(3, "car", 25, 3.5, v=-10, hw=0.9),  # parked, not moving in
                ],
            }
        )
    write_jsonl(risk / "tracks.jsonl", frames)
    write_jsonl(risk / "alerts.jsonl", list(alerts))
    if labels:
        (session / "labels.json").write_text(json.dumps({"expectations": labels}))
    return session, risk


def test_candidates(tmp_path):
    alert = {"t": 1005.0, "event": "start", "kind": "fcw", "level": "warning", "obj": 2, "d": 15}
    session, risk = drive(tmp_path, alerts=[alert])
    c = lab.candidates(session, risk)
    types = sorted(x["type"] for x in c)
    assert types == ["alert", "pedestrian", "signal"]
    ped = next(x for x in c if x["type"] == "pedestrian")
    assert ped["obj"] == 1 and ped["video_s"] < 3
    sig = next(x for x in c if x["type"] == "signal")
    assert sig["obj"] == 2 and sig["why"] == "read as left"
    assert next(x for x in c if x["type"] == "alert")["video_s"] == 5.0


def test_reviewed_alerts_are_not_asked_again(tmp_path):
    alert = {"t": 1005.0, "event": "start", "kind": "fcw", "level": "warning", "obj": 2, "d": 15}
    old = {
        "should_warn": False,
        "kinds": ["fcw"],
        "from": 4.0,
        "to": 6.0,
        "lead": 0,
        "note": "False alarm. Reviewed",
    }
    session, risk = drive(tmp_path, alerts=[alert], labels=[old])
    assert all(x["type"] != "alert" for x in lab.candidates(session, risk))


def test_write_replaces_only_its_own_labels(tmp_path, monkeypatch):
    old = {"should_warn": False, "kinds": ["fcw"], "from": 40.0, "to": 43.0, "lead": 0, "note": "by hand"}
    session, risk = drive(tmp_path, labels=[old])
    monkeypatch.setattr(lab, "SESSIONS", session.parent)
    monkeypatch.setattr(lab, "REVIEW", tmp_path / "review")
    root = tmp_path / "review" / "t"
    root.mkdir(parents=True)
    events = lab.candidates(session, risk)
    for n, e in enumerate(events, 1):
        e |= {
            "n": n,
            "drive": session.name,
            "clip": f"clips/{n}.mp4",
            "box": {"x": 0.5, "y": 0.5, "w": 0.1, "h": 0.1},
        }
    (root / "events.json").write_text(json.dumps(events))
    ped = next(e for e in events if e["type"] == "pedestrian")
    sig = next(e for e in events if e["type"] == "signal")
    answers = {ped["clip"]: {"a": "yes", "mark": 4.2}, sig["clip"]: {"a": "left"}}
    (root / "answers.json").write_text(json.dumps(answers))
    for _ in range(2):  # writing twice gives the same file
        lab.write(argparse.Namespace(set="t"))
    labels = json.loads((session / "labels.json").read_text())
    assert labels["expectations"][0]["note"] == "by hand"
    new = labels["expectations"][1]
    assert len(labels["expectations"]) == 2
    assert (
        new["should_warn"]
        and new["kinds"] == ["pedestrian"]
        and new["event_time"] == 4.2
        and new["lead"] == 1.0
    )
    assert [s["side"] for s in labels["signals"]] == ["left"]
    assert (session / "labels.json.bak").exists()


def test_tag_adds_and_removes(tmp_path):
    import argparse
    import json

    from ida_ml import label

    s = tmp_path / "2026-12-20T10-00-00_cx5"
    s.mkdir()
    (s / "labels.json").write_text(json.dumps({"expectations": []}))
    label.tag(argparse.Namespace(sessions=[str(s)], tags=["rain", "fog"], remove=False))
    assert json.loads((s / "labels.json").read_text())["tags"] == ["fog", "rain"]
    label.tag(argparse.Namespace(sessions=[str(s)], tags=["rain", "fog"], remove=True))
    assert "tags" not in json.loads((s / "labels.json").read_text())
