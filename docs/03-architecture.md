# 3. Architecture

## 3.1 Repository layout (created in M0)

Modules marked for later milestones (Perception, Tracking, WorldModel, Risk, Alerts, Transport, OBD)
are added when their milestone starts; M0 has DriveCore, Capture, Recording, Replay, Anonymizer,
DriveUI, Scene3D and the two CLIs.

```
intelligent-driving-assistant/
├── CLAUDE.md                  # guidance for Claude Code (written from real code in M0)
├── README.md
├── docs/                      # these documents
├── App/                       # Xcode project: thin iOS app (iPhone + iPad)
│   ├── IDA.xcodeproj          # hand-written project; IDA/ is a synchronised folder group
│   ├── Config/                # Base.xcconfig (+ git-ignored Signing.local.xcconfig)
│   └── IDA/                   # app entry point, screens, assets (Info.plist keys are build settings)
├── Packages/
│   └── DriveKit/              # Swift package: all app logic, builds for iOS and macOS
│       ├── Package.swift
│       ├── Sources/
│       │   ├── DriveCore/     # shared types: timestamps, frames, samples, geometry math
│       │   ├── Capture/       # camera, location, motion sources (live)
│       │   ├── Recording/     # session writer (video + sensor logs)
│       │   ├── Replay/        # session reader, replays a drive as if live
│       │   ├── Perception/    # Core ML / Vision model runners
│       │   ├── Tracking/      # multi-object tracker, Kalman filters
│       │   ├── WorldModel/    # ego state + tracked objects in vehicle coordinates
│       │   ├── Risk/          # rules that turn the world model into hazards
│       │   ├── Alerts/        # prioritisation, cooldowns, speech, sounds
│       │   ├── Transport/     # iPhone → iPad stream (M5)
│       │   ├── OBD/           # OBDLink MX+ client (M7)
│       │   ├── Anonymizer/    # face + plate blurring
│       │   ├── DriveUI/       # design system + reusable SwiftUI views (HUD, alerts, panels)
│       │   ├── Scene3D/       # RealityKit: 3D scene view, AR overlay layer, 3D models
│       │   │   └── Resources/ # USDZ models, materials
│       │   ├── ida-replay/    # macOS command-line tool
│       │   └── ida-anonymize/ # macOS command-line tool
│       └── Tests/
├── ml/                        # Python (uv): datasets, training, export, evaluation
│   ├── pyproject.toml
│   ├── src/ida_ml/            # session reader, dataset builders, training, export
│   ├── configs/
│   └── notebooks/
├── models/                    # exported .mlpackage files (git-ignored, rebuilt by script; see models/README.md)
└── data/                      # git-ignored: sessions/ (raw copies from the phone), anonymized/, datasets
```

The app target only wires things together and shows screens. Everything testable lives in
`DriveKit`, so the Mac can run the same perception and risk code on recorded drives.

## 3.2 Data flow

```
 ┌──────────── Frame sources ────────────┐
 │ LiveCamera (iPhone)  │  ReplaySession  │   same protocol: FrameSource
 └───────────┬───────────────────────────┘
             │ FramePacket (pixel buffer, timestamp, camera intrinsics)
             ▼
 ┌──────────── Perception (per frame, different rates) ────────────┐
 │ Detector 15–30 fps │ Signs on crops │ Lanes 15 fps │ Depth 5–10 fps │ Pose on pedestrians │
 └───────────┬─────────────────────────────────────────────────────┘
             │ Detections
             ▼
 Tracking ── object IDs, boxes over time, image-space velocity, scale change
             │
             ▼
 WorldModel ── objects in vehicle coordinates (distance, lateral offset, relative speed)
             │   + ego state (speed, heading, acceleration, location, speed limit, lanes)
             │   ◄── SensorSources: Location, Motion, (OBD in Part 2)
             ▼
 Risk ── hazards with severity and confidence (FCW, pedestrian, cut-in, red light, speeding, ...)
             │
             ▼
 Alerts ── priority, hysteresis, cooldown → banner + voice
             │
             ├──► DriveUI + Scene3D on iPhone (AR video, 3D scene, map, HUD)
             └──► Transport → iPad (M5)
```

### Concurrency model (Swift terms explained)
- The camera delivers frames on its own background queue.
- Each pipeline stage is an **actor** (a Swift object that processes one request at a time, like an
  asyncio task that owns its state, so no locks are needed).
- **Latest-frame-only back-pressure**: if a stage is busy, older frames are dropped instead of
  queued. Freshness matters more than completeness.
- Heavy models (depth, signs) run less often and their results are attached to the nearest frames.
- The UI reads a small `@Observable` snapshot of the world model on the main thread. The 3D scene
  interpolates object positions between snapshots so motion stays smooth at 60 fps even when
  perception runs at 20–30 fps.

## 3.3 Time synchronisation

All samples are stamped with the same monotonic clock (host time, in seconds since boot):
- Camera frames: the sample buffer presentation timestamp (host clock).
- Motion: `CMDeviceMotion.timestamp` (same uptime base).
- Location: `CLLocation.timestamp` is wall-clock; converted once at session start using a
  measured wall-clock ↔ uptime offset, which is stored in the session.
- OBD (Part 2): stamped on reception.

## 3.4 Recording session format

One folder per drive:

```
2026-12-04T17-42-10_cx5/
├── meta.json         # app version, device model, car, camera format, intrinsics, mount calibration,
│                     # clock offsets, anonymization status
├── video.mov         # HEVC 1920×1080 @ 30 fps (wide camera); optional video_uw.mov (ultra-wide)
├── frames.jsonl      # per frame: index, host time, exposure, ISO, lens position, intrinsics if changed
├── location.jsonl    # lat, lon, altitude, speed, course, accuracies
├── motion.jsonl      # 100 Hz: attitude, gravity, user acceleration, rotation rate
├── heading.jsonl     # compass heading
├── device.jsonl      # thermal state, battery, dropped frames, FPS (1 Hz)
├── detections.jsonl  # M1: per analysed frame, normalised boxes (class key `c`, confidence `p`)
├── perf.jsonl        # M1: detection fps, inference and capture-to-result latency (1 Hz)
├── tracks.jsonl      # M2: per analysed frame, ego (speed, yaw rate, pitch), lead id and every
│                     #     tracked object: distance ± std and source, lateral, range rate/accel, TTC
├── alerts.jsonl      # M2: alert start / escalate / end with level, object and the figures behind it
├── road.jsonl        # M3: per analysed frame, lane-line polylines (`lanes`), drivable share, signs
│                     #     (class `c`, classifier `p`, detector `pd`) and lights (state `s`, detector `pd`, optional arrow
│                     #     `a` with confidence `pa`), image space
│                     #     and `markings` (optional: `c` crossing/stop_line, `near`/`far` edges as two
│                     #     normalised points, left first; `far` only for crossings)
├── labels.json       # optional: expected alerts (synthetic scenarios, labelled event clips)
└── obd.jsonl         # Part 2: PID, raw response, decoded value
```

JSON Lines keeps the format readable from Python (`pandas.read_json(lines=True)`) and Swift. If size
becomes a problem, motion can move to a binary format later. Roughly 4–5 GB per hour of driving.

How often models run live depends on heat (`AnalysisRates`), per second:

| Phone | Detector | Lanes | Signs |
|---|---|---|---|
| nominal | 20 | 10 | 4 |
| fair | 20 | 7.5 | 3 |
| serious (3D view and map paused) | 15 | 5 | 2 |
| critical | 10 | 3 | 1 |
| standing still | ≤ 10 | ≤ 2 | 1 |

Frames the lane model skipped have `lanes_read: false` in `road.jsonl`. The lane model sees only the
bottom 272 rows of the frame scaled to 640x360 (the top quarter is sky; `ida.full_height` in its
metadata), a third less work, and `LaneSegmenter` pads its masks back to full frame.

## 3.5 Mount calibration and geometry

Calibration screen (M0/M1), done once per car and mount:
1. Enter the camera's height above the road (measured with a tape).
2. Tilt (pitch) and roll come from the gravity vector while parked on flat ground.
3. A horizon line and centre guide are drawn on the preview to check alignment.
4. Saved as a per-car profile (CX-5, CX-60, MX-5, Kodiaq, Pajero). Cars added to the app later join the saved
   list (`CarProfileStore.merged`).

Distance from road geometry, for a point at image row `y` on the road:

```
angle_below_horizon = pitch + atan((y - cy) / fy)
distance            = camera_height / tan(angle_below_horizon)
```

Distance from known width: `distance = fx * real_width / width_in_pixels`.

Time to collision from scale change between frames `t-Δt` and `t`:

```
s   = width_t / width_(t-Δt)
TTC = Δt / (s - 1)        # valid when s > 1 (object approaching)
```

Pitch is updated continuously from motion data to handle braking dive and road slope.

Gravity doesn't show where the phone points sideways. `MountEstimator` measures it while driving
straight: the average slope of the lane lines is the phone's angle, and the average lane centre is the
middle of the car. The result is saved in the car profile (`mount_heading`, `mount_offset`, also in
each session's `meta.json`), and the next drive starts from it until it has measured enough itself;
with no saved value the phone is assumed to point straight ahead. (On 12 Dec it took 23 minutes of
town driving to measure; until then side positions were about 0.4 m off at 10 m.)

The corridor shown on screen is half the car plus 0.25 m each side. Collision alerts need more: a
vehicle's nearer edge must come within 0.5 m of the path's middle, or 0.2 m when it stands or creeps
(under 4 m/s). Real lead cars span the middle (median −0.3 m on the 12 Dec drive); parked cars and
buses at stops sit just beside it and caused most false "brake" alerts.

## 3.6 Risk engine

Each rule reads the world model and produces a `Hazard` (type, object ID, severity, confidence,
time-to-event). First rules and starting thresholds (tuned on recordings):

| Hazard | Trigger (initial) |
|---|---|
| Forward collision warning | Object in ego path, TTC < 2.5 s and closing |
| Brake now (critical) | Object in ego path, TTC < 1.4 s |
| Short following distance | Time headway < 1.0 s at > 30 km/h (2 s is the recommended rule) |
| Lead vehicle braking | Lead car decelerating sharply (scale growth / brake lights) |
| Pedestrian entering road | Pedestrian in or moving toward ego path corridor; higher priority for children and at zebra crossings |
| Cut-in / lane change | Tracked vehicle's lateral motion crossing into ego lane |
| Red light / stop sign | Approaching with speed not decreasing enough to stop |
| Speeding | Speed > current limit + margin, held for a few seconds |
| Lane departure | Crossing lane line at speed without matching steering cue |
| Animal on road | Animal in or near ego path |

Added after the first real drives (`RiskRules.Config`): collision alerts also need a track older than
0.4 s, enough deceleration still required after a reaction time (2.5 m/s² to warn, 5 to say brake),
and a driver who isn't already braking enough. Vehicles don't alert in tight turns (over 0.2 rad/s),
and oncoming ones only when squarely in a straight path. A red light needs detector confidence ≥ 0.5,
must hang above the horizon and must not be something the sign model reads as a sign.

"Ego path corridor": the projected area in front of the car, from lane lines when visible, else a
fixed-width corridor bent by the current yaw rate (from the gyroscope).

## 3.7 Alerts

- **Levels**: Info (silent), Caution (visual), Warning (visual + tone), Critical (visual + tone + voice).
- **Rules**: a hazard must persist for N frames before alerting; one voice alert at a time; cooldown
  per hazard type and object; Critical pre-empts everything.
- **Voice**: short pt-PT phrases ("Peão à frente", "Trave", "Criança a atravessar").
- Every alert is logged with its inputs so false alerts can be reviewed on the Mac.

## 3.8 Replay and testing

- `ReplaySession` implements the same `FrameSource` and sensor protocols as the live sources.
- `ida-replay` (macOS) runs the full pipeline on a recorded drive and writes detections, tracks,
  hazards and alerts to JSON for analysis in Python, optionally with an annotated video.
- The iOS Simulator runs the app in **Replay mode** on a short bundled clip, which is how the UI is
  developed without a car.
- Integration tests replay short labelled clips and check expected alerts fire (and false ones don't).
