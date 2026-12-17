# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

IDA (Intelligent Driving Assistant): an iPhone on the windshield records and (from M1) analyses the road,
with alerts on the iPhone and later an iPad. Personal use, Portugal, Mazda cars (CX-5 first), a Škoda Kodiaq and a 1998 Mitsubishi Pajero. The
plan lives in `docs/` (start at `docs/README.md`, milestones in `docs/04-roadmap.md`).

**Milestones are started only when the user says so ("Start M1").** Don't begin the next one on your own.

The user is a senior ML engineer who is new to Swift/iOS: explain the iOS/Swift concepts that new
code introduces, briefly.

## Commands

Swift package (all logic; builds for iOS and macOS). Run from `Packages/DriveKit`:

```bash
swift build
swift test                                   # all suites (Swift Testing)
swift test --filter GeometryTests            # one suite; --filter also takes a test name
swift run ida-replay demo --out ../../data/sessions   # synthetic 20 s drive, no camera needed
swift run ida-replay demo --scenario all --out ../../data/sessions   # following / stopped-traffic / lead-braking / steady / road-rules / lane-drift / town / arrow-lights / cut-in / pedestrian / cyclist / animal / child, with labels.json
swift run ida-replay risk <session>          # tracker → world model → alerts → data/risk/<name> (tracks + alerts jsonl)
swift run ida-replay eval ../../data/sessions   # alerts vs labels.json: pass table, warning margins, false alerts / 30 min
swift run -c release ida-replay report ../../data/sessions --note "what changed"   # M6: eval at every frame + hot, by conditions/kind/class → data/reports/<date>_<model set>/report.md|json, vs the previous one
swift run -c release ida-replay bench ../../App/IDA/Models ../../models/optimized/w8   # ms per prediction of each model on this Mac, side by side
swift run ida-replay compare ../../data/detections/<name> ../../data/detections-w8/<name>   # two detect --road runs of one drive, frame by frame (eval/report take --detections <folder>)
swift run ida-replay check <session>         # stream rates, gaps, sync; perf/memory per 10 min, stalls (docs/10-post-drive-checklist.md)
swift run ida-replay events <session> --from 12 --seconds 2 --kinds motion,location
swift run ida-replay brakes <session>
swift run ida-replay summary <session>       # what the trip-summary screen shows: distance, speeds, alerts, hard braking
swift run ida-replay detect <session>        # detector on every frame → data/detections/<name> (jsonl + annotated.mov), vs live
swift run ida-replay detect <session> --road --no-video   # also lanes/lights/signs (App/IDA/Models) → road.jsonl
swift run ida-replay detect <session> --road --from 1135 --seconds 20   # only part of the drive
swift run ida-replay risk <session> --road ../../data/detections/<name>   # risk with model-read road instead of recorded
swift run -c release ida-replay markings <image-folder>   # crossing/stop-line finder on still images → JSON lines
swift run -c release ida-anonymize <session> --out ../../data/anonymized   # needs the plate model and IDAObjectDetector (or --no-plates / --no-people)
```

App (thin SwiftUI shell over DriveKit). Run from `App/`:

```bash
xcodebuild -project IDA.xcodeproj -scheme IDA -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max' -derivedDataPath ../.build/DerivedData build
```

Also used: `iPad Pro 11-inch (M5)`. Install/launch with `xcrun simctl install <udid> ../.build/DerivedData/Build/Products/Release-iphonesimulator/IDA.app` and `xcrun simctl launch --terminate-running-process <udid> dev.local.ida` (bundle id is `$(IDA_BUNDLE_PREFIX).ida`, so it differs once `Signing.local.xcconfig` exists: launching `dev.local.ida` then opens an old build). Add `-fake-camera` (and `-fake-hot` for a hot phone, `-fake-day` for day colours) to the launch to see the recorder as on a phone (no picture; recording cycles a sample alert through the four levels) and check its layout. The Simulator has no camera and no motion: use Sessions → "Demo drive" (pick a scenario) to exercise replay; the synthetic video has no real objects, so choose Detections → "Recorded" to see tracking, alerts and the 3D view. To try automatic start, turn Auto on in the recorder and drive a simulated route: `xcrun simctl location <udid> start --speed=14 38.7369,-9.1427 38.7468,-9.1460` (then `--speed=0.2` for standing, `clear` when done). `App/IDA/Launch/StartDriveIntent.swift` is the "Start drive" Shortcuts action. Long-run test without a car: copy real drives into the app's Documents/Sessions (`cp -cR`, an APFS clone) and launch with `-soak <minutes>`: it replays them in a loop (detector re-run) and writes memory, detection rate and latency every 30 s to Documents/Diagnostics/soak.jsonl (`App/IDA/Diagnostics/SoakTest.swift`).

Python (`ml/`, uv, Python 3.12):

```bash
uv sync                     # base deps; add --extra video (PyAV) or --extra export (PyTorch, ultralytics, coremltools)
uv run pytest -q            # one test: uv run pytest tests/test_session.py::test_name
uv run ruff check . && uv run ruff format --check .
uv run ida-session <session-or-folder>
uv run --extra export ida-export-detector   # YOLO11s COCO → models/detector + App/IDA/Models/IDAObjectDetector.mlpackage (AGPL weights; ask first)
uv run --extra notebook jupyter lab notebooks/review_detections.ipynb   # live vs replay detections
uv run --extra export ida-export-plates --size s   # downloads AGPL weights from Hugging Face; ask the user first
uv run --extra export ida-export-lanes        # TwinLiteNet (MIT), bottom 272 rows of 640x360 → App/IDA/Models/IDALaneSegmenter.mlpackage
uv run --extra export ida-train-lights crops|atlas|train|report   # BDD100K + ATLAS (non-commercial) → IDALightState
uv run --extra export ida-train-arrows crops|train|report   # ATLAS (data/datasets/atlas, non-commercial) → IDALightArrow
uv run --extra export ida-signs report|yolo|train-detector|export-detector|crops|train-classifier   # MTSD + GTSRB → IDASignDetector, IDASignClassifier
uv run --extra video --extra export ida-brakelamp crops --sessions ../data/sessions --blur-plates   # own drives (needs data/risk tracks) → data/datasets/brakelamp
uv run --extra video ida-brakelamp sheet && uv run --extra export ida-brakelamp train   # review sheet; → IDABrakeLamp
uv run --extra export ida-intent build && uv run --extra export ida-intent train   # PIE annotations (data/datasets/intent/PIE) → crossing-intent weights for CrossingIntent.swift
uv run --extra export ida-optimize-models   # 8-bit palettised copies of App/IDA/Models → models/optimized/w8 (never overwrites the app's)
uv run --extra video ida-label build <session>... --set <name>   # moments from data/risk/<name> → clips in data/review/label/<name>
uv run ida-label serve <name>   # answering page on 127.0.0.1:8765 (raw video: local only); then: uv run ida-label write <name> → labels.json
uv run ida-label tag <session> --tags rain   # conditions the sensors can't tell, for the report's breakdown
uv run --extra video ida-label retime <session>@<label time>... --set <name>   # re-mark when labelled events happened (then serve, write)
```

## Architecture

- `Packages/DriveKit` holds everything testable. Modules: `DriveCore` (types, clock, geometry, session
  format, car profiles, M5 `AutoRecorder` = automatic start/stop rule, M6 `SessionCleanup` = which drives
  to delete for space), `Capture` (camera/location/motion/heading/device sources, iOS only where
  needed), `Recording` (HEVC writer + JSONL logs), `Replay` (session reader, `DemoSessionBuilder`,
  checks), `Perception` (M1: `Detector` = Core ML via Vision, `PerceptionEngine` = latest-frame-only
  pipeline shared by live and replay, `PerfMeter`, `DetectionComparison`; M3: `RoadReader` = lanes,
  light-state, light-arrow and sign models, each optional, output `RoadFrame` → `road.jsonl`; `MarkingExtractor` finds
  zebra crossings and stop lines from the lane mask + luma), `Anonymizer` (Vision faces +
  Core ML plate model, each on the whole frame and 6 tiles, + head of each detected person), `Tracking` (M2: `ByteTracker`, two-round IoU matching, Kalman per
  box), `WorldModel` (M2: distance from ground + size cues fused by inverse variance, range Kalman,
  TTC, ego path from yaw rate, lead vehicle; M3: `LaneTracker` fits lane lines in metres,
  `MarkingTracker` puts crossings/stop lines on the ground; M4: per-track brake-lamp probability `brakeLamp`
  from `RoadFrame.lamps`, and `turnSignal` from `TurnSignalDetector`: blink at 1–2.5 Hz in the amber share
  of each box side, read by `AmberMeter` into `RoadFrame.signals`; person `facing` angle from `FacingEstimator`
  on Vision body poses read by `PoseReader` into `RoadFrame.poses`; `child` from `ChildEstimator`: two of body
  proportions, a taller person beside them, height against the people around; `intent` from `CrossingIntent`, logged only), `Risk` (M2: `RiskRules` → `AlertEngine` with
  persistence/release/cooldown; `DrivePipeline` = tracker→world→rules→alerts, the one path used live,
  in app replay and by `ida-replay risk/eval`; M3: `RoadTracker` (speed limit, confirmed signs, relevant
  light, road type → default limit, marked "assumed") and `RoadRules`; M4: cut-in rule in `RiskRules.cutIns`, pedestrian-entering rule in `RiskRules.pedestrians` (and a waiting-at-a-zebra caution in `RiskRules.waiting`), cyclist-passing (1.5 m) and animal-on-road rules in `RiskRules.cyclists`/`animals` (pedestrians need a crossing nearby
  unless someone steps out fast at the kerb; children count from further out and warn earlier); `SessionRiskRunner`, `LabelEvaluator`; M5: `TripSummary` = distance, speeds, route, alerts from `alerts.jsonl` (or the pipeline rerun when the live one didn't run) and hard braking, grouped into episodes; M6: `Evaluator`/`Evaluation` = the scoring behind `eval` and `report`, split by conditions (day/night, speed band, labels.json `tags`) with per-class detection/track statistics), `DriveUI`
  (design system, HUD components, `DetectionOverlay`, `WorldOverlay` AR v2, `AlertPill`, `EdgeGlow`,
  `RoadScene` = UI-side scene value so DriveUI doesn't depend on Risk; M6 `SceneQuality` = what the 3D view drops when warm), `Scene3D` (RealityKit car/phone
  scene and `RoadSceneView`, the 3D chase view, with M4 predicted-path arrows from `RoadScene.predictedPath`;
  `IDA_RENDER_DIR=<dir> swift test --filter RenderSnapshot` renders it to a PNG offscreen; `CarModel` loads a bought car model
  from `App/IDA/CarModels/car-<id>.usdz` when present, made by `tools/blender/export_car.py`, see
  `models/README.md`; otherwise `StylisedCar` builds one), `Link` (M5: iPhone→iPad over Bonjour
  `_ida-drive._tcp` + TCP, messages framed as type·length·payload, `LinkServer` on the phone,
  `LinkClient` on the iPad with ping/pong clock estimate and reconnect; video: `LinkVideoEncoder` HEVC 720p,
  sent only from keyframes, `LinkVideoAssembler` → `AVSampleBufferDisplayLayer` on the iPad). CLIs `ida-replay`, `ida-anonymize` are macOS.
- The app's `PerceptionModel` (`App/IDA/Perception/`) wraps the engine for SwiftUI; the camera queue
  feeds it through the lock-protected `PerceptionInlet`. The detector is bundled from the git-ignored
  `App/IDA/Models/IDAObjectDetector.mlpackage` (Xcode compiles it); without it the app shows "No detector".
  `DriveModel` runs `DrivePipeline` on each detection result (ego from GPS speed + the lock-protected
  `MotionHistory`) and maps it to `RoadScene`/`AlertPresentation`; `AlertSounder` plays tones and the
  pt-PT voice. While recording, the recorder logs `tracks.jsonl` and `alerts.jsonl`.
  `PhoneLink.shared` (App/IDA/Link) advertises from launch on iPhones and publishes each pipeline result,
  live or replayed; `DisplayModel`/`DisplayView` are the iPad screen. `NSBonjourServices` is in
  `App/Config/Info.plist` (merged with the generated one: arrays can't be `INFOPLIST_KEY_*`). Two
  Simulators (iPhone + iPad) find each other: replay a demo drive on the iPhone to drive the iPad.
- `App/IDA.xcodeproj` is a hand-written project (no XcodeGen) whose `IDA/` folder is a synchronised
  group: new Swift files there are picked up automatically. Package targets must be added to the
  pbxproj by hand. Info.plist keys are `INFOPLIST_KEY_*` build settings. The "Stamp build" script phase
  writes `IDABuildCommit` (short hash, `+` if uncommitted changes) and `IDABuildDate` into the built
  Info.plist (script sandboxing is off for the app target so it can run git); the home screen and
  `DeviceInfo.appVersion` (saved in each session's `meta.json`) show them.
- Signing: `App/Config/Base.xcconfig` optionally includes the git-ignored
  `App/Config/Signing.local.xcconfig` (copy the `.example`; sets `DEVELOPMENT_TEAM` and
  `IDA_BUNDLE_PREFIX`). Never commit team IDs or Apple IDs.
- `ml/src/ida_ml/session.py` reads the same session format from Python (pandas, `merge_asof` by time).

## Conventions that span files

- **One clock.** Every sample's `t` is host time in seconds (`mach_absolute_time`, `HostClock`). Camera
  PTS is converted to host time with `CMSyncConvertTime`. `meta.json`'s `clock.wall_minus_host` maps to
  wall time. Never mix in `Date()` for sync.
- **Session format**: folder `YYYY-MM-DDTHH-MM-SS_<car>` with `meta.json`, `video.mov` (HEVC), and
  `frames/location/motion/heading/device/detections/perf/tracks/alerts/road(/obd).jsonl`, plus optional
  `labels.json` (expected alerts and turn signals, for `ida-replay eval`; real drives via `ida-label`). Detections are normalised boxes,
  top-left origin, class key `c`. snake_case keys, ISO-8601 dates. Change it in
  Swift (`SessionMeta`, `Samples`) and Python together; `test_session.py` reads a Swift-written session.
- **Mount**: landscape, phone top edge to the LEFT (USB-C right), interface `landscapeRight`, sensor
  buffers unrotated. Camera axes from device axes: x = −y_dev, y = −x_dev, z = −z_dev. Pitch/roll and
  ground distance come from `Geometry` in DriveCore; don't re-derive them in views.
- **Core Motion sign**: `BrakeEventFinder.deceleration` is `−az` (device-frame user acceleration, z = out of
  the screen) and yaw is `−rx`; both confirmed against GPS on the first real drives (10 Dec 2026).
- **Vision confidence**: use `observation.confidence`. `labels[0].confidence` is rescaled to sum to 1, so a
  0.25 guess reads 0.99. Sessions recorded with builds up to commit 570af10 hold the wrong scores: re-run
  `ida-replay detect --road` before tuning on them.
- **Vision regions of interest**: with the Swift Vision API, face boxes (`DetectFaceRectanglesRequest`) found inside
  `regionOfInterest` come back in whole-frame normalised coordinates, but a `CoreMLRequest` detector's
  `RecognizedObjectObservation`s come back relative to the region (measured with the cropped sign detector,
  16 Dec 2026): `SignDetector` maps them back. Check with a known frame before relying on either.
- **Sideways mount angle** comes from `MountEstimator` (lane lines while driving straight); lateral positions
  in `WorldSnapshot` already have it removed. Use `intrinsics.turned(by: heading)` to project them. The app
  saves it in the car profile (`mountHeading`/`mountOffset`) so the next drive starts from it.
- **Reports and model versions**: `ida-replay detect` writes `models.json` (SHA-256 of each model used)
  next to its output; `report` names replays made with other models as stale. A report is only for its
  model set: re-run `detect --road --no-video` on the real drives after changing a model.
- **Diagnostics** (app): `DiagnosticsLog.shared` keeps errors, detection/camera stalls while recording,
  heat changes, memory warnings and MetricKit crash/hang reports in Documents/Diagnostics (Device ›
  Diagnostics). Log new failure paths there.
- **Heat**: `AnalysisRates.live(thermal:standing:)` sets how often the detector, lane and sign models run live
  (20/10/4 a second when cool); replay uses `.full`. `lanes_read: false` in `road.jsonl` means the lane model was
  skipped, not that there are no lanes. Check rule changes with `ida-replay risk|eval --heat serious` too.
- **Focus**: `CameraSource.focusFar()` sweeps the lens and locks it (autofocus picks the windshield at night);
  not yet confirmed on the phone.
- **Privacy**: raw sessions stay on the phone/Mac. Anything used for datasets must be anonymised
  (`meta.anonymization.status` = `anonymized`, or `not_applicable` for synthetic) —
  `load_for_dataset` enforces this. `ida-anonymize` never modifies its input.
- `data/` and `models/` contents are git-ignored (except `models/README.md`).
- UI: dark "night" theme, Liquid Glass panels via `.drivePanel()`, severity colours from `DriveTheme`;
  see `docs/09-ui-ux.md`.
- Core ML models whose raw tensors the app reads (lanes) must export **Float32 outputs**: in the
  Simulator, Float16 multi-array outputs come back as all zeros (compute stays fp16).
- iOS 27 SDK deprecates the classic `AVAssetWriter`/`AVAssetReader` calls,
  `AVPlayerItemVideoOutput.copyPixelBuffer` (its replacement returns `CVReadOnlyPixelBuffer`, which
  the detector doesn't take yet) and `CLLocationManager.headingOrientation`; they are still used on
  purpose (migration is pending).
