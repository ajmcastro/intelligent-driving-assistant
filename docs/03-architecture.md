# 3. Architecture

## 3.1 Repository layout

```
intelligent-driving-assistant/
├── README.md, CLAUDE.md       # overview; commands and conventions for Claude Code
├── docs/                      # these documents
├── App/                       # Xcode project: thin SwiftUI app (iPhone + iPad)
│   ├── IDA.xcodeproj          # hand-written project; IDA/ is a synchronised folder group
│   ├── Config/                # Base.xcconfig (+ git-ignored Signing.local.xcconfig)
│   └── IDA/                   # screens, view models, Models/ (Core ML, git-ignored), CarModels/ (git-ignored)
├── Packages/DriveKit/         # Swift package: all logic, builds for iOS and macOS, tested on the Mac
│   └── Sources/
│       ├── DriveCore/         # shared types: clock, samples, session format, geometry, Kalman, car profiles
│       ├── Capture/           # camera, location, motion, heading, device sources (live, iOS)
│       ├── Recording/         # HEVC writer + JSON Lines logs
│       ├── Replay/            # session reader, synthetic DemoSessionBuilder, sync checks
│       ├── Perception/        # Detector, PerceptionEngine, RoadReader (lanes/lights/signs), markings, poses, amber
│       ├── Tracking/          # ByteTracker: two-round IoU matching, Kalman per box
│       ├── WorldModel/        # objects in metres, ego, lanes, markings, mount, brake lamps, signals, facing, child, intent
│       ├── Risk/              # RiskRules + RoadTracker/RoadRules → AlertEngine; DrivePipeline; eval tools
│       ├── Anonymizer/        # face + plate blurring
│       ├── DriveUI/           # design system, HUD, AR overlays, alert pill, edge glow
│       ├── Scene3D/           # RealityKit 3D chase view, car models
│       ├── Link/              # iPhone → iPad: Bonjour, framed TCP messages, clock estimate, reconnect
│       ├── ida-replay/        # macOS CLI: detect, risk, eval, demo, check, …
│       └── ida-anonymize/     # macOS CLI
├── ml/                        # Python (uv): session reader, training, Core ML export, labelling tool
├── tools/blender/             # car model export script
├── models/                    # exported .mlpackage files (git-ignored; see models/README.md)
└── data/                      # git-ignored: sessions, detections, risk outputs, datasets, review clips
```

The app target only wires things together and shows screens. Everything testable lives in
`DriveKit`, so the Mac runs the same perception and risk code on recorded drives as the phone does
live. The iPhone → iPad link (M5) sends each pipeline result to the iPad; the OBD client (M7) is not
built yet.

## 3.2 Data flow

```mermaid
flowchart TD
    subgraph Sources["Frame and sensor sources"]
        CAM[Camera 1080p30<br/>live] 
        REP[Recorded session<br/>replay]
        SEN[GPS · motion 100 Hz · heading]
    end
    CAM --> PE
    REP --> PE
    PE[PerceptionEngine<br/>latest frame only] --> DET[Detections<br/>boxes, classes]
    PE --> RR[RoadFrame<br/>lanes, markings, lights, signs,<br/>brake lamps, amber, poses]
    DET --> TR[ByteTracker<br/>IDs, Kalman boxes]
    TR --> WM[WorldModel<br/>distance, lateral, closing speed,<br/>TTC, ego path, lanes, child, intent]
    RR --> WM
    SEN --> WM
    RR --> RT[RoadTracker<br/>speed limit, relevant light,<br/>STOP, road type]
    WM --> RK[RiskRules + RoadRules<br/>hazards]
    RT --> RK
    RK --> AE[AlertEngine<br/>persistence, release, cooldown]
    AE --> UI[HUD · AR overlay · 3D scene<br/>tones · pt-PT voice]
    AE --> LOG[tracks.jsonl · alerts.jsonl]
```

`DrivePipeline` (tracker → world model → rules → alerts) is the one path used live in the app, in
the app's replay screen and by `ida-replay risk` / `eval` on the Mac, so a replayed drive gives the
alerts the phone would have given.

### Concurrency model (Swift terms explained)
- The camera delivers frames on its own background queue and hands them to the engine through a
  lock-protected inlet (`PerceptionInlet`); motion samples go into a lock-protected history.
- **Latest-frame-only back-pressure**: if a model is busy, older frames are dropped instead of
  queued. Freshness matters more than completeness.
- Slower models (lanes, signs, lights) run at their own rates (`AnalysisRates`, set by the phone's
  heat) and their latest result is attached to the next frames.
- The UI reads small `@Observable` snapshots (`@Observable` is SwiftUI's way to redraw a view when a
  property it reads changes, like a reactive store) on the main thread. The 3D scene interpolates
  object positions between snapshots so motion stays smooth at 60 fps.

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
├── perf.jsonl        # M1: detection fps, inference and capture-to-result latency (1 Hz); M6: memory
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

## 3.6 Tracking and world model

- **Tracking** (`ByteTracker`, after ByteTrack): every track's box is predicted forward with a
  constant-velocity Kalman filter; detections above 0.5 are matched first by IoU, then detections
  between 0.2 and 0.5 are matched to the tracks still unmatched (a partly hidden car often comes back
  with a low score, and this keeps its ID). New tracks need 2 hits; tracks are dropped after 1 s unseen.
- **Distance** has two cues, fused by inverse-variance weighting: where the box touches the road
  (accurate near, error growing with distance²) and the box size against a typical real size per
  class (error proportional to distance, so it wins far away). While a car is near, its real width is
  learned, so the size cue stays accurate as it moves away. A constant-acceleration Kalman filter per
  track gives closing speed and acceleration; it is told only about the frame-to-frame jitter, not
  the slow bias, so bias doesn't create false motion.
- **Time to collision** comes from the box's growth rate (independent of distance errors), checked
  against the filtered range and converted to the front bumper.
- **Ego path**: from the lane lines when seen (`LaneTracker`, lines in metres), else bent by the yaw
  rate from the gyroscope. Lateral positions have the phone's sideways mount angle removed
  (`MountEstimator`).
- **Per-object attributes** (M4): brake-lamp probability, blinking turn signal, which way a person
  faces, child flag, crossing-intent score. See [Models](05-ml-pipeline.md#53-the-models).

## 3.7 Risk rules and alerts

Each rule reads the world model (and `RoadState` for road rules) and produces a `Hazard`: kind,
object, level and the figures behind it. Every threshold is a field of a `Config` struct with a
comment on why it has that value, most of them tuned on labelled drives.

| Alert (pt-PT text) | Fires when |
|---|---|
| Forward collision ("Atenção à frente") | Object in our path, time to collision short, and the deceleration still needed after a reaction time is ≥ 2.5 m/s² while we aren't braking enough |
| Brake now ("Trave!") | Same, ≥ 5 m/s² needed |
| Short following distance ("Distância curta") | Time headway < 1 s above 30 km/h, held 3 s |
| Lead vehicle braking ("Carro à frente a travar") | The car we follow decelerates sharply; by day cancelled when its brake lamps read off |
| Cut-in ("Carro a entrar") | A vehicle beside us moves sideways into our path ahead |
| Pedestrian entering ("Peão a atravessar") | A person walking into our path who we would reach soon; needs a zebra crossing nearby unless they step out fast at the kerb; children count from further out and warn earlier |
| Pedestrian waiting ("Peão na passadeira") | Someone at the kerb of a zebra we reach in 1–4 s without slowing (caution) |
| Cyclist ("Ciclista: 1,5 m") | We would pass a cyclist closer than 1.5 m (the legal minimum) |
| Animal on road ("Animal na estrada") | An animal on or walking into our path |
| Speeding ("Acima do limite") | Over the current limit by a margin, held 2 s; road-type default limits only as a caution |
| Red light ("Sinal vermelho") | The light for going straight on is red and stopping needs more than a gentle deceleration |
| STOP ahead ("STOP à frente") | A STOP sign or its stop line ahead at speed, unless a green light runs the junction |
| Crossing ahead ("Passadeira") | A zebra crossing (paint or sign) reached within a few seconds (info) |
| Lane departure ("Saída de faixa") | Drifting over a lane line at speed without turning |

**AlertEngine** turns hazards into alerts: a hazard must persist (per kind, 0.2–3 s), an alert stays
at least 1.5 s and ends 0.7 s after its hazard, and the same alert on the same object waits 4 s
(30 s for headway, 15 s for road rules) before it can return. Levels: **Info** (silent), **Caution**
(visual), **Warning** (visual + tones), **Critical** (faster tones + pt-PT voice, ducking music).
Every alert start, escalation and end is logged with its figures to `alerts.jsonl` for review.

## 3.8 Replay and testing

- `RecordedSession` + `VideoFrameReader` replay a drive through the same engine as the live camera.
- `ida-replay detect` runs the models on every frame (optionally with an annotated video), `risk`
  runs `DrivePipeline` and writes tracks and alerts, `eval` scores alerts against `labels.json`
  (see [evaluation](05-ml-pipeline.md#56-evaluating-the-whole-system)).
- `DemoSessionBuilder` writes synthetic drives (rendered video, sensors, detections, road reads and
  labels) for 14 scenarios, so every rule has a deterministic test with no car; the Simulator uses
  them through Sessions → Demo drive.
- Swift Testing suites cover geometry, tracking, every rule (including cases cut from real drives),
  the session format and the 3D scene (an offscreen render: `IDA_RENDER_DIR=<dir> swift test
  --filter RenderSnapshot`).
