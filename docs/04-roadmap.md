# 4. Roadmap

Milestones run in order and **start only when the owner says so** (e.g. "Start M0"). Each one ends
with something that runs and can be tried, plus a short review before the next starts.

Size: S = days, M = 1–2 weeks, L = several weeks (part-time, rough).

Device checks still to run are listed in the [device test backlog](#device-test-backlog).

| Milestone | Goal | Size |
|---|---|---|
| [M0](#m0--foundations-and-drive-recorder) | Repo, app skeleton, design system, drive recorder, replay, blurring | M |
| [M1](#m1--live-view-hud-and-first-detection) | Live AR view with HUD and pretrained object detection | M |
| [M2](#m2--tracking-distance-and-forward-collision-warning) | Tracking, distance, time to collision, forward collision alerts, 3D scene view | L |
| [M3](#m3--signs-traffic-lights-and-road-markings) | Portuguese signs, speed limit, traffic lights, lanes, crosswalks | L |
| [M4](#m4--vulnerable-road-users-and-intent) | Children, crossing intent, animals, cut-ins, turn signals, brake lights (done 16 Dec, gaps listed) | L |
| [M5](#m5--ipad-display-and-alert-experience) | iPad companion display, alert design, voice | M |
| [M6](#m6--hardening-and-evaluation) | Heat, battery, performance, evaluation set, false-alert tuning | M |
| [M7](#m7--obd-connection-cx-5) | OBDLink MX+ connection and logging (CX-5) | M |
| [M8](#m8--car-data-features-and-other-cars) | Car-data features, CX-60, MX-5, Kodiaq and Pajero profiles | M |

---

## Device test backlog

iPhone tests started on 10 Dec 2026 (two CX-5 drives, day 17 min and night 21 min); the iPad is not
tested yet. Run the checks in this order (later ones depend on earlier ones) and tick them off here.

First drives: far too many alerts (538 collision and lead-braking alerts and 62 red lights in 38 min;
26 and 6 when the recordings are replayed with the fixes). Causes fixed:
wrong Vision confidence field, own bonnet seen as a car, parked and oncoming cars counted as in the path, phone turned sideways by 2.6°, signs and tail lights read as red lights.
Neither drive has braking above 0.25 g, so real dangers are only covered by the synthetic scenarios.

- [ ] Check on the next drive: few false alerts, real ones still given.
- [ ] Check the far-focus sweep on the phone: the night drive was focused on the windshield more than
  half the time (`lens` and intrinsics in `frames.jsonl`).
- [ ] Red lights at night with sharp video: the stricter detector threshold (0.5) misses a real red in the
  blurred night recording (835 s, confidence at most 0.41). Re-check the threshold once focus works.
- [ ] Heat: "serious" after about 10 min on both drives. Now models run less often (`AnalysisRates`, about
  half the model time when cool, a quarter when hot), the 3D view and map pause when hot, and the home
  screen's 3D car no longer renders behind the recorder. 41-min drive (12 Dec, evening, not charging):
  fair at 10 min, serious at 15.6 min and for the rest; detection held its 15 fps target; battery 80 → 60 %
  (about 40 % less drain per minute than before). Better, not solved. The lane model now sees only the
  bottom 272 rows of its 640x360 input (4.0–4.4 vs 6.7 ms; lanes and alerts unchanged on two replayed trips),
  about a sixth less model time in all: to check on the next long drive.
- [ ] Brake alerts: 9 critical "brake" alerts on the 12 Dec drive, most with nothing close in the lane
  (parked cars and buses at stops just beside the path, phone angle not yet measured). Collision alerts
  now need a real overlap with the path (`RiskRules.Config.movingGap`/`standingGap`) and the phone angle
  carries over between drives. Replayed: brake 9 → 2, forward collision 31 → 8, lead braking 20 → 12
  (all alerts 105 → 67); first two drives 33 → 30 and 33 → 31; scenarios 8/8 at every heat level.
  Check on the next drive.
- [ ] Lead braking in queues (checked 12 Dec, replayed): of 12 lead-braking alerts on the 12 Dec drive, 3 were real
  (gap fell to 4–5 m); most others came from a 0.2–0.4 s wobble in a far car's box size (distance from
  size only, ±3 m) that the range filter reads as 3–6 m/s closing. A measured-distance trend check, a
  longer persistence (0.3 s), deceleration minus its uncertainty and a larger size-cue jitter each either
  removed almost nothing or delayed the hard-braking scenario below 1.5 s; none kept. Needs a cue the
  box size can't fake: brake lights (M4).
- [x] Speed-limit signs reviewed (12 Dec): 199 sightings on three drives, contact sheets in
  `data/review/signs` (local). Sign-based limit changes were right except two from the speed discs on
  the back of a lorry/coach ("80", "100"), now ignored (`DrivePipeline.isOnVehicle`), and one 12 s
  "90" from a blurred sign. Still misread with low confidence: "zona 3.5t", "Velocidade controlada 50"
  (as 60/80), round prohibition signs at night. `ida-replay risk` marks limits from the road type
  "(assumed)".
- [x] Blurring of faces fixed (12 Dec; checked on 200 frames of the 10 Dec city trip, picked where
  people and near vehicles are). Before: Vision on the whole 1920x1080 frame found only 230 faces in
  30,877 frames, and people on a crossing, a driver getting out and a cyclist stayed sharp. Now faces and
  plates are also searched on 6 overlapping tiles (cropped by hand: `CoreMLRequest` with a region of
  interest returned misplaced boxes), and the top 22 % of every "person" box from `IDAObjectDetector` is
  blurred as a head. After: no readable face on the 200 frames; plate boxes wider than 20 % of the frame
  or taller than wide are dropped (they covered whole cars). About 50 min for a 17 min drive (was 7).
- [ ] Plates the model misses (same check, 4 of 130 vehicle frames): a city bus, a white van, a scooter
  and the car behind it. Needs the plate model fine-tuned on Portuguese plates (see
  docs/07-privacy-and-anonymization.md). Until then, look at the review sheet before using a session.
- [x] Camera vs motion timing (12 Dec drive): image motion between frames against the gyroscope gives
  +4 to +16 ms (motion samples slightly late) wherever the phone turns enough to measure (correlation
  0.7–0.99), within half a frame. At the one real hard stop (1,537 s, 0.31 g) +6 ms. The "-1.09 g" event at
  960 s is the phone being knocked (4.6 g, 1,000 °/s rotation), not braking.
- [ ] Recorder panel swap: rebuilding the camera preview on each swap froze the camera and the app for
  about 10 s (four 9 s gaps on 12 Dec). The camera and 3D views are now created once and only moved;
  check that swapping while recording leaves no gap (`ida-replay check`).
- [ ] M5 on the devices: iPad latency (< 250 ms) and reconnect (< 5 s) over peer-to-peer Wi-Fi; alert
  voice loud enough over road noise; trip summary after a real drive; automatic start and stop on a
  drive with no touch (does the car cut USB power with the ignition? does GPS read 0, not −1, when
  standing?); the "Start drive" shortcut from a Bluetooth automation.
- [ ] M6 on the phone: after a long drive, Device › Diagnostics shows no detection or camera stall
  (or says when and for how long); a crash report arrives after a crash; the reduced 3D view and the
  8-bit models (once copied into the app) against the originals in Xcode's Core ML performance
  report, and on heat over the same drive.
- [ ] M6 done: 1-hour winter drive in one go without the pipeline stopping (see M6 "Done when"); steps
  and pass conditions in the [long-drive checklist](10-post-drive-checklist.md). Two on different days
  are better than one.
- [x] Start of a recording: no gap in the video, with the iPad connected and without (18 Dec, build ac8135f).
- [ ] First recording after an install, opened from the home screen (not run by Xcode): no "Video encoder took …"
  entry in Device › Diagnostics. Tells the debugger from a slow first recording.
- [ ] When a long trip happens anyway: 2 hours or more in one go, same checklist. Not needed for M6.
- [ ] Summer (June 2027 or later): 1-hour drive or longer in sun without the pipeline stopping, phone
  charging; note the thermal state over time, how long the hot rates last, and any stall or shutdown.

- [ ] M0: 30-minute drive records with no dropped frames and no thermal shutdown (`ida-replay check`).
  17 and 21 min: no drops, but thermal state "serious" from about 10 min. 41 min (12 Dec): 7 camera drops,
  four 9 s gaps from panel swaps (fixed), "serious" from 15.6 min, no shutdown.
- [x] M0: camera and motion align within one frame (sharp brake: motion spike vs video, `ida-replay brakes`).
  12 Dec: +4 to +16 ms, see above.
- [ ] M0: anonymiser sample check (faces and plates on 200 frames). 12 Dec: faces pass; 4 plates missed
  (see above), so not passed until the plate model is fine-tuned.
- [ ] M1: ≥ 20 fps detection for 30 minutes, never below 15 fps (detection chip, `perf.jsonl`).
  First drives: median 25 fps, lowest 12.6, below 15 fps for 8–9 s per drive. Not met.
- [ ] M1: glass-to-overlay latency < 150 ms (film a stopwatch through the app).
- [ ] M1: replay matches live (`ida-replay detect <session>`, review notebook).
- [ ] M1: day/night switch thresholds feel right (dusk, tunnel), overlay readable in sun.

- [x] M2: yaw-rate sign (`EgoState.yawRate = −rotationRate.x`) and brake sign (`BrakeEventFinder`):
  both confirmed against GPS course and speed on the first drives.
- [ ] M2: distance validation, task 9 (parked cars at measured 10/20/30/40 m; error < 15 %). In the
  AR view a box that doesn't sit on its car means the distance is off.
- [ ] M2: event-clip set, task 10 (30–50 real clips with `labels.json`; `ida-replay eval <folder>`).
  Re-tune the warning margins: synthetic scenarios warn only 1.6–2.2 s early.
  12 Dec: 119 alert clips from the three drives reviewed (`data/review/events`, answers.json), labels.json
  written for each drive (unsure clips left out); `ida-replay eval data/sessions --replayed` scores them
  per alert kind. Real / false: crossing 15/7, stop sign 5/11, red light 4/6, speeding 1/17, headway 1/5,
  forward collision 0/21, lead braking 0/19, brake 0/2, lane departure 0/4. Seven STOP-sign alerts came
  at junctions whose traffic light was green (the light rules there). Only alerts the app gave were
  reviewed, so missed warnings are not counted yet.
  Fix: no STOP or crossing reminder within 8 s of a green light ahead (`RoadState.greenLightSeen`): false
  STOP reminders 14 → 12, false crossing reminders 12 → 7, one real crossing reminder lost (15 → 14); real
  STOP and red-light alerts all kept. The light is often confirmed only after the STOP alert, so most
  remain. When hot (`--heat serious`) only 5 of 15 real crossings are reminded (lane model runs less).
  13 Dec drive (2026-12-13T14-17-42_cx5): 5 red-light alerts, 3 false. Each was a left-turn red light
  read as an unsure full disc (and once beside a green straight-on arrow). Fix: a light read as a turn
  arrow far more often than surely as a disc is a turn arrow (`RoadTracker` turn hints, from every
  detection), a lone guessed turn arrow gives no red, and a green straight-on arrow beats a red disc.
  Red-light false alarms 9 → 6, real ones 6/6 kept. The other 6 (older drives) read surely as discs.
  Collision alerts (14 Dec): most false forward-collision and lead-braking alerts came from the range
  filter's closing speed overshooting after a few jumpy distances (nose dipping, bumps), and from things
  we drove past (parked cars, buses at stops, people on the pavement, a bus crossing ahead). Fix: the
  closing speed is capped by the plain distance trend (1 s; 0.4 s for a braking car ahead, so the
  lead-braking scenario still warns ≥ 1.5 s ahead on all 30 noise seeds) and, for a vehicle not surely
  oncoming, by our own speed + 0.5 m/s; an object whose sideways drift clears our path before we reach it
  doesn't alert (`WorldObject.trendClosing`, `lateralRate`). False alarms: fcw 21 → 3, lead braking
  19 → 7, brake 2 → 0; no new collision alerts anywhere on the four drives. No real collision alert was
  labelled yet, so missed ones can't be counted.
  Speeding (14 Dec): false alerts came from limits kept long after a junction (a 30 read in town was
  applied 18 minutes later) and from lower limits applied when read, ~3 s before reaching the sign. Fix:
  a posted limit ends after a junction turn (≥ 60° within 20 s after the sign; then the road type's
  assumed default), every limit change applies at its sign, and speeding must last 2 s (was 3 s, when
  lower limits applied on reading). False speeding alerts 17 → 5, the real one kept.
  13 Dec drive reviewed (43 clips): on the motorway the limit jumped between 120/80/70/50/40 because
  the 60/40 and 70/50 signs of every exit slip road were read as ours (several have an arrow plate
  under them). Fix: a limit ≥ 30 km/h below our speed, passed above 70 km/h, applies only if the car
  slows to within 20 km/h of it in 8 s; else it was an exit's. Removes the exit limits checked by eye;
  labelled false speeding alerts stay 12 / 24. Still open: small overshoots (5–10 km/h) just after a
  sign that was for a slip road, and 80s read from signs 7–8 m to the left (other carriageway?). An
  arrow-plate class in the sign model would settle the slip-road case.
  STOP (14 Dec): 18 of 20 false STOP reminders were still given. 12 were signs of side streets or of the
  far side of a junction: at their closest still > 6 m to the right, or on the left. Fix: a STOP sign
  (and the stop line after it) counts only when it stands between 2 m left and 6 m right of the camera
  (`SeenSign.lateral`). False 18 → 6, real 6/6 kept (they came within 1.2–5.1 m).
  Crossings when hot (14 Dec): reminders kept at nominal / serious / critical heat were 18 / 12 / 2 of
  24 (23 at full rate). The same paint is read as a crossing when its far edge is found and as a
  stop line when not, and the two split its sightings; now a stop-line read at a crossing's near edge
  counts for it. Crossings get their own 6 s cooldown (two real ones 12 s apart on 13 Dec), and
  `ida-replay --heat` paces only frames the phone read lanes on. Now 23 / 22 / 10 of 24; one found
  crossing (13 Dec 1439 s, zebra and sign) wasn't reminded before. Critical heat still loses most.
  Lane departure and following too close: no measurable cue separates the labelled real from false
  ones (lane changes look like drifts without the indicator); both are silent Cautions, kept as is.
  Lead braking (14 Dec): the 8 alerts on the labelled drives were a car 15–30 m ahead "closing" at
  3–5 m/s for under a second, the driver not slowing; for 5 the box didn't grow (ground distance
  jumping over bumps). Now the box width must also show closing > 1.5 m/s over the short window
  (`WorldObject.sizeClosing`, "tcw"). False lead braking 7 → 4 of 19 (fcw 3 → 1), scenarios unchanged.
  Speeding (14 Dec): of the 12 false alerts left, 6 came from limit signs with a plate under them
  (exit arrows ↗ under 60s; checked on crops). A limit sign with a wide plate (aspect ≥ 1.4, about its
  width) directly under it in half its readings is not applied; a square plate (blue minimum-speed
  disc under an 80) doesn't count. A posted limit also ends 30 m past a yield or STOP sign on our
  side (within 10 m right), as after a turn: a 30 before a yield was kept for 20 s. Assumed limits
  need 10 km/h over. False 12 → 7 of 24, real 2/2. Left: an 80 with a minimum-50 disc (VCI-like
  road) at 85 km/h, which is over the sign; and 40/60s read while going 6–10 over just after them.
  Red light (14 Dec): of the 5 false alerts left, 2 came while turning at a junction (40° and 15° in
  3 s; real ones ≤ 5°): the reds were the other road's. One was a red beside our green (58 green
  readings to 13 red). Now a red is ignored after turning ≥ 10° in 3 s, or when green readings ahead
  outnumber red 2:1 over 1.5 s. False 5 → 2 of 9, real 6/6. Left: tail lights of cars ahead at night
  read as red lights; no car is detected around them and neither box shape, growth nor height
  separates them from real lights yet (brake-light model, M4).
  STOP (14 Dec, second pass): 3 of the 6 false reminders left came from STOP signs 52–58 m away,
  before the junction's light was in view (it was green). STOP signs now remind from 45 m, and green
  readings outnumbering red 2:1 count as a green junction. False 6 → 3 of 20, real 6/6. Left: STOP
  signs at red lights, which the labels count both ways (2 real, 1 false).
  Synthetic drives under `--replayed` (16 Dec): the three that failed there (road-rules red light, town
  crossing ×2; all pass on recorded road) failed because the models read the drawings poorly: the drawn
  crossing sign scored 0.36–0.42 in two renders and 0.82–0.92 in a third, the drawn red light detector
  0.26–0.30, then state 0.38. Refreshing their 9 Dec model reads (old-style scores) changed nothing.
  `--replayed` now keeps the recorded detections and road for synthetic sessions (`meta.synthetic`),
  which test the rules: 80/95 (was 77), real drives unchanged.
  Red light and STOP (16 Dec, all five drives): red-light false alarms 4 → 2 of 10, STOP 5 → 4 of 27,
  real ones all kept (6/6, 11/11); `--heat serious` unchanged. Red: the two night ones (10 Dec 487 s
  and 1098 s) were blurred tail lights of the car ahead and a round red sign in our headlights, read
  as big red lights just above the horizon line (0.1–0.2 m; real lights by day 3–4 m, once 0.2 m on a
  slope). At night a light must now stand 1 m above it (`nightLightAbove`, from `Ego.daylight`). STOP:
  at 10 Dec 990 s our light was green but another lane's red was always in view, so the 2:1 vote never
  called it green. Greens read 3 times in 1.5 s, down to detector 0.25, now mark a junction run by
  lights (`RoadState.junctionLightSeen`, no STOP reminder for 8 s) whatever reds are seen; as many
  amber readings forget it. Any colour, or no amber reset, lost 2 real STOPs: red read at the sign
  (12 Dec 2123 s) and a far green turning amber (2277 s). Left: the 13 Dec left-turn red (read as a
  full disc 24 times, left arrow 6, our green not detected); a green 1 s too weak at 10 Dec 263 s;
  STOP misread on radar signs (13 Dec 995 s); two plain false STOPs (10 Dec 344 s, 12 Dec 2217 s).
  Crossings (14 Dec): 7 of the 9 false reminders were painted "crossings" with no crossing sign on
  motorways and dual carriageways: lane arrows and dashes lined up across 8.3–11.7 m (real ones
  without a sign ≤ 7.2 m). Paint wider than 8 m now needs a crossing sign. False 9 → 3 of 15, real
  unchanged; 4 unlabelled reminders also removed, all lane arrows on checking. Left: crossing signs
  read at 53–62 km/h with no crossing found (like a real one at 58 km/h).
- [ ] M2: Depth Anything V2 Small, task 3 (heat and fps cost on the phone; keep only if it helps the
  distance error).
- [ ] M2: 3D scene ≥ 30 fps next to perception, detection fps unchanged; time to first frame of the
  3D view (about 10 s in the Simulator, should be < 1 s on the phone).
- [ ] M2: alert tones and the pt-PT voice are audible over music and ducking ends after the alert;
  alerts appear on the hazard side.

- [ ] M3: lane lines on real Portuguese roads (motorway, national road, town): seen in ≥ 90 % of
  daylight frames; the AR lines sit on the paint; lane-departure alert on a deliberate drift, none on
  normal driving. Check the left/right drift sign on the phone.
- [ ] M3: sign reading on real drives (speed limits, STOP, crossings): limit shown correctly
  ≥ 95 % of the time; light state on real lights, day and night (trained on US and German lights).
- [ ] M3: arrow lights at real Portuguese junctions (trained on German lights): no red-light alert
  for a red turn arrow when straight on is green; alert kept when the light for straight on is red.
- [ ] M3: zebra crossings and stop lines on Portuguese roads (tuned on US BDD100K only): crossing
  alert before real zebras, AR bars on the paint, few false crossings; town entry/exit panels read
  and the assumed 50/90 limits switch at the panels.
- [ ] M3: road models' cost: lanes every frame + lights + signs at 5 Hz must keep detection
  ≥ 20 fps (`road.jsonl` `ms`, `perf.jsonl`); 3D map panel smooth while driving.
- [ ] M4: phone cost of the new readers: body poses (`PoseReader`, 12–15 ms a read on the Mac) and the
  amber meter, with detection still ≥ 20 fps and the heat level no worse (`road.jsonl` `ms`, `perf.jsonl`).
- [ ] M4: brake lamps at night: record a night drive behind braking cars, add its "on" crops to
  `ida-brakelamp` and check whether lamps can be used at night (now ignored when `daylight` is false).
- [ ] M4: turn signals live, by day: blinking lamps on the 3D view when a car ahead indicates; label
  them with `ida-label` (now 16/25 read, 50/52 quiet replayed; done-when target 80 %).
- [ ] M4: children and animals on real roads: `kid` set for children near the road and not for adults on
  steep streets or people sitting; the pedestrian alert earlier for a child; an animal alert only for
  animals on or entering the road (none recorded yet).
- [ ] M4: cyclist passing: no alert when overtaking with ≥ 1.5 m, alert when closer (none recorded yet).
- [ ] M4: waiting-at-a-zebra caution ("Peão na passadeira") on real crossings: given for someone at the
  kerb we reach in 1–4 s without slowing, and silent for people walking along the pavement.
- [ ] M4: crossing intent (`int` in tracks.jsonl, logged only): label people who stepped out and those
  who didn't, and check whether it separates them on our drives (PIE test AUC 0.77) before any rule uses it.
- [ ] M4: night red lights: real reds at night still alert after the 1 m height rule (`nightLightAbove`;
  only daytime reds were checked); and the left-turn red beside our green (13 Dec) on new junctions.

If the M1 speed targets fail, the first fix is a smaller detector (YOLO11n) or a lower input size;
later milestones should not assume more than ~20 fps of detections.

---

## M0 — Foundations and drive recorder

**Goal:** collect good, synchronised, privacy-safe data and be able to replay it anywhere.

**Tasks**
1. Repository: folder layout from [Architecture](03-architecture.md#31-repository-layout),
   `.gitignore`, root `README.md`. (Done without Git LFS: models are git-ignored and rebuilt by
   script, see `models/README.md`.)
2. Xcode project `IDA` (iPhone + iPad, SwiftUI) and Swift package `DriveKit` with `DriveCore`,
   `Capture`, `Recording`, `Replay`, `Anonymizer` modules.
3. Device capability report: on first launch, log the iPhone 18 Pro Max camera formats, frame rates,
   lenses and intrinsics to a file.
4. Live sources: wide camera 1920×1080 @ 30 fps (video stabilisation **off**, it distorts geometry),
   intrinsics delivery on; location (automotive navigation); device motion 100 Hz; heading;
   thermal state and battery.
5. Recorder: session format from [Architecture](03-architecture.md#34-recording-session-format),
   large Start/Stop button, screen kept awake, session list, export through the Files app / Finder.
6. Mount calibration screen: camera height entry, tilt/roll from gravity, horizon overlay, per-car
   profile (CX-5 first).
7. `ReplaySession` + `ida-replay` macOS tool printing synchronised streams; Python session reader
   in `ml/src/ida_ml/session.py`.
8. Anonymizer: `ida-anonymize` (macOS) blurs faces (Apple Vision) and number plates (pretrained
   plate detector) in recorded video; marks the session as anonymised. See
   [Privacy](07-privacy-and-anonymization.md).
9. `ml/` Python project with `uv`, linting (ruff), tests (pytest).
10. Design system v1 in `DriveUI` ([UI, UX and 3D](09-ui-ux.md)): colour/severity tokens for day and
    night, typography, materials, base components, Xcode Previews. Recorder, session list and
    calibration screens built with it (calibration with a 3D car model showing the phone position).
11. `CLAUDE.md` written from the real code and commands.
12. Data collection: record at least 5 hours with the CX-5 covering town, rural roads, motorway,
    roundabouts, night and rain if possible.

**Done when**
- A 30-minute drive records with no dropped frames and no thermal shutdown (thermal log reviewed).
- Camera and sensor streams align within one frame (checked with a sharp brake event: motion spike vs
  video).
- `ida-replay` and the Python reader load the same session and agree on timestamps.
- Anonymised video has faces and plates blurred on a manually checked sample (zero misses on 200
  random frames with visible faces/plates, or misses listed and fixed).
- The app runs in the Simulator in Replay mode.

---

## M1 — Live view, HUD and first detection

**Goal:** see what the car sees, with objects labelled, in real time.

**Status (Dec 2026):** built and checked in the Simulator and on the Mac (tasks 1–7). The "done when"
figures need drives on the iPhone: the live screen's detection chip shows fps and latency, and
`perf.jsonl` / `detections.jsonl` in each session feed `ida-replay detect` and the review notebook.

**Tasks**
1. Live screen: full-screen camera preview, HUD with speed (km/h), heading, location, clock, thermal
   indicator, FPS.
2. Convert a pretrained YOLO11 (COCO) to Core ML in `ml/`; keep only relevant classes (person,
   bicycle, car, motorcycle, bus, truck, train/tram, traffic light, stop sign, animals).
3. `Perception.Detector`: runs the model through Vision on the Neural Engine, latest-frame-only.
4. AR view v1: overlays drawn in perspective (ground-anchored markers, distance marks on the road),
   labels and colours from the design system; HUD strip in glass material; day/night themes.
5. Replay mode identical to live mode (same pipeline, frames from a session).
6. `ida-replay --detect` writes detections JSON + annotated video; Python notebook for review.
7. Performance logging: per-stage latency, FPS, thermal state.

**Done when**
- ≥ 20 fps detection on the iPhone with overlays, sustained for 30 minutes without throttling below
  15 fps.
- Glass-to-overlay latency < 150 ms (measured by filming a stopwatch through the app).
- Detections on replay match the live run on the same session.

---

## M2 — Tracking, distance and forward collision warning

**Goal:** the first real safety feature: warn before hitting what is in front.

**Status (Dec 2026):** tasks 1, 2, 4–8 built and checked on the Mac and in the Simulator (synthetic
scenarios: `ida-replay demo --scenario all`, then `ida-replay eval`, all pass with no false
alerts; in the app, Sessions → Demo drive → "Stopped traffic ahead", replay with Detections →
Recorded). Task 3 (Depth Anything) is deferred until device tests show whether distance needs it.
Tasks 9–10 and the "done when" figures need real drives (see the device test backlog).

**Tasks**
1. Multi-object tracker (ByteTrack-style) with stable IDs; Kalman filter per track.
2. Geometry: ground-plane distance, known-size distance, scale-based TTC
   ([formulas](03-architecture.md#35-mount-calibration-and-geometry)); fused per track.
3. Depth Anything V2 Small (Core ML) at 5–10 fps as an extra distance cue; benchmark heat cost and
   keep only if it helps.
4. Ego path corridor from yaw rate (lanes come in M3).
5. Risk rules: forward collision warning, brake now, short following distance, lead vehicle braking.
6. Alerts module v1: levels, persistence, cooldowns, tone, edge glow on the hazard side, alert pill.
7. **3D scene view v1** (RealityKit): stylised road, ego car and road-user models at tracked
   positions, smooth interpolation, risk colours, chase camera; mini view on iPhone, swappable with AR.
8. AR view v2: 3D boxes standing on the road and ego path ribbon, aligned with the video through the
   matched virtual camera.
9. Distance validation: record drives with known distances (parked cars at measured distances, and
   lead car with GPS logger if available) and compare.
10. Event-clip test set: cut 30–50 clips (approaching stopped traffic, normal following) and label
   whether an alert should fire.

**Done when**
- Distance error < 15 % at 10–40 m on validation recordings.
- On the event-clip set: all "should warn" clips warn at least 1.5 s before the event; fewer than one
  false warning per 30 minutes of normal driving.
- 3D scene runs at ≥ 30 fps alongside perception without lowering detection FPS below the M1 target;
  design reviewed with screen recordings from day and night drives.

---

## M3 — Signs, traffic lights and road markings

**Goal:** understand the road rules around the car.

**Status (Dec 2026):** built and checked on the Mac and in the Simulator: lanes (TwinLiteNet, MIT,
Core ML), `road.jsonl`, lanes in the world model (ego path from lanes), `RoadTracker` (speed limit,
confirmed signs, relevant light), risk rules (speeding, red light, STOP, crossing, lane departure),
HUD limit badge, sign dock and light indicator, AR and 3D lanes, 3D map panel. Synthetic scenarios
`road-rules` and `lane-drift` pass `ida-replay eval`. Model training (Python, `ml/`), all on the Mac GPU:
the one-class sign detector is YOLO11s fine-tuned on MTSD (+ BDD100K signs) at 1280 px, 60 epochs
(val P 0.85, R 0.70, mAP50 0.78, mAP50-95 0.56; recall counts every tiny distant sign); the sign
classifier uses MTSD crops + GTSRB + rendered Portuguese signs (val accuracy 98.7 %, weakest
roundabout 93 %); the traffic-light state classifier is trained on BDD100K (US) + ATLAS (German).
With BDD100K alone it read many German reds as yellow (red recall 64 % on the ATLAS test split, now
97 %); on BDD100K val red is 91 %, green 97 %, off 90 %, yellow only 58 %. With every road model reading the
synthetic `road-rules` drive, the 40 sign is read and the speeding alert passes; the red light is
read but warns 2.3 s ahead instead of 3 s, because the drawn light is small at range.
Town entry/exit and motorway/expressway panels (6 new classifier classes, val 0.81–1.0) set road-type
default limits (town 50, rural 90, expressway 100, motorway 120), shown as an "assumed" badge and
capped at Caution; limit raises apply at the sign, not when read. Zebra crossings and stop lines
(`MarkingExtractor`: transverse lines in the lane mask plus evenly spaced bars in the image; on 400
BDD100K images crossing recall 0.65, 0.73 for crossings ahead, false positives 1 %) are placed on the
ground by `MarkingTracker`, drawn in AR and 3D, and feed the crossing alert, the stop-line STOP alert
and the red-light distance. The synthetic `town` drive passes with recorded and with model-read road.
Arrow lights: `IDALightArrow` (ATLAS, 64 px crops, lights ≥ 28 px) reads circle / left / right /
straight / straight+left / straight+right. ATLAS test split, ≥ 28 px: 92 % right; 78 % are sure
(p ≥ 0.7) and 98.5 % of those are right; a light for going straight is taken for a turn arrow in about
0.4 %. The two combined arrows are not in that split; they were only checked on held-out training
drives from the same city. `RoadTracker` follows the light for going straight on; a turn arrow counts
only when no other light shows up for 1 s. Limit: the app doesn't know the route, so turning on a red
arrow while straight on is green gives no warning. The synthetic `arrow-lights` drive passes with
recorded and with model-read road. DTLD could still be added to the training data. Real-road checks are in the device test backlog.

**Tasks**
1. Sign taxonomy from the Portuguese RST: priority and danger signs, prohibitions, mandatory signs,
   speed limits (all values), end-of-limit, town entry/exit, crosswalk, school zone.
2. Dataset: Mapillary Traffic Sign Dataset + GTSRB + auto-labelled Portuguese frames from M0
   recordings, corrected in CVAT/Label Studio.
3. Train sign detector (+ crop classifier for fine classes like speed values); export to Core ML.
4. Speed limit state: last seen limit, reset by town-exit / end-of-limit signs and road-type defaults;
   shown on HUD.
5. Traffic lights: detection + state classifier (red/amber/green, arrows), relevance to ego lane.
6. Lanes and markings: lane lines (solid/dashed), zebra crossings, stop lines; overlay on video.
7. Ego path corridor from lanes when visible.
8. Risk rules: speeding, red light / stop sign approach, lane departure, zebra crossing ahead.
9. UI: lanes and crosswalks in the 3D scene and AR view; sign artwork tags docking into the HUD;
   speed-limit badge; 3D map view (MapKit, realistic elevation) with heading-up and drive trail.

**Done when**
- Speed-limit signs: ≥ 95 % recall on a Portuguese test set; displayed limit correct ≥ 95 % of the
  time on test drives.
- Lane lines visible in good daylight conditions ≥ 90 % of frames on motorways and main roads.
- Red-light and stop-sign warnings work on labelled event clips.

---

## M4 — Vulnerable road users and intent

**Goal:** anticipate what pedestrians, cyclists and other vehicles are about to do.

**Status: done (16 Dec 2026), with known gaps.** All tasks below are built and checked on the five
labelled drives (10–15 Dec, 2.5 h) and the synthetic scenarios (14/14 pass, also hot). Closed by the
owner before the "done when" figures could be met, because they need more real drives (next week).
Gaps carried forward (checks in the [device test backlog](#device-test-backlog)):
- Crossing intent: too few labelled cases to measure. Of 4 people seen entering our lane, 3 are left
  out (we were already slowing); the last was warned 0 of 1 (12 Dec 894 s, first detected as they
  stepped in). The intent model is logged (`int`) but no rule uses it.
- Cut-ins: 1 of 5 marked cut-ins warned (0.19 s after the line); the 4 missed were slow merges
  25–30 m ahead with no danger afterwards, and catching them quadrupled false cut-ins. One more missed
  on the CX-60 drive (1012 s).
- Turn signals: 16 of 25 read (64 %, target 80 %), left at that (amber reader); a learned lamp
  classifier needs more labelled blinking cars.
- Not seen on a real road yet: children stepping out, animals, cyclist passes, brake lamps at night,
  the zebra-waiting caution, night red lights after the 1 m rule; phone cost of poses not measured.
- False alerts in normal driving: 23 in 16.4 min replayed (target < 1 per 30 min, an M6 goal); left by
  kind: crossing 4/39, STOP 4/27, cut-in 3/43, red light 2/10, pedestrian 2/20.

**Tasks**
1. Pedestrian pose (Vision) on pedestrian crops; real-world height estimate from geometry.
   Height, first version (14 Dec): `WorldObject.height` (`hm` in tracks.jsonl) is the size the world model
   already learns from the ground distance while the person is near. Not good enough for children yet: on
   the drives many adults read 1.1–1.3 m (slopes, kerbs, feet hidden by cars), median 1.2 m on 12 Dec.
   People on a bicycle/motorbike box are marked `riding` (`ride`) and not treated as pedestrians.
   Pose, first version (14 Dec): Vision's built-in body-pose request on the 4 tallest people (≥ 60 px), at
   the lane model's rate (≤ 10/s), each on a crop with a 100 % margin around the box (tight crops gave a
   pose for 5 % of people, this 43 %); joints saved in `road.jsonl` (`poses`, `Session.poses` in Python).
   `FacingEstimator` turns each pose into a facing angle (0° towards the camera, ±180° away, +90° towards
   the image's right): shoulder width over torso height and which shoulder is where give towards/away,
   and the side the person shows (their left joints seen with more confidence than their right) plus the
   nose give left/right; averaged per track over 1 s (`face` in tracks.jsonl), for 27 % of the larger
   people on 12 Dec. At both zebra-crossing alerts the people faced our path 1–2 s before it; in crowds
   and at night they are too small. Tried in the pedestrian rule (instead of, or as well as, "near a
   crossing"): no better on the four drives (facing is missing for most false ones), so the rule doesn't use
   it yet; kept for the intent model. About 12–15 ms per read on the Mac; not yet measured on the phone.
   Pose crops (15 Dec): the 100 % margin left a crop about 4× taller than wide, which Vision shrinks into
   a square, so people came out small. A square of 2.5× the person's height centred on them (kept in the
   frame) finds a pose for 53–57 % of 236 people in five town stretches (old crop 28 %; 1.3× 45 %, 3× 56 %,
   4.5× 36 %, 6× 11 %), at the same cost (one read per person). On the four drives: 2.5–4× more poses, `face`
   on 47 % of person frames (was 20 %), `kid` tracks 15 (was 13); alerts and eval unchanged, nominal and
   `--heat serious`.
2. Child vs adult classifier (height + body proportions); "vulnerable pedestrian" flag.
   First version (15 Dec), no trained model: `ChildEstimator` marks a person a child when two of
   three cues agree: eyes-to-ankles over eyes-to-neck under 6 from body poses (adults about 7, 2 %
   of readings under 5.5; needs a box 80 px tall, so from about 20 m), a box under 0.8 of a taller
   person's whose feet are on the same image row (walking together, true on slopes), and a learned
   height under 0.8 of the median of the people seen in the last 10 s. Absolute heights can't be
   used: on the 12 Dec town drive most adults read 0.6–1.3 m (downhill streets, raised pavements).
   On that drive 13 people were marked: 4 children; 3 people sitting or crouching; 2 riders not
   recognised as riders; 4 adults on steep streets. None on the other drives. For a child the pedestrian alert
   counts away from crossings from 3.5 m out and 0.9 m/s (adults: 2.5 m, 1.2 m/s), allows 1 s
   slack and warns from 2.5 s. On the synthetic `child` scenario (walking out at 1.5 m/s beside a
   parent) that moves the alert from 0.66 s to 0.96 s before the child is in front of the car.
   The alert reads "Criança a atravessar". The four drives give the same alerts as before, at normal
   and serious heat. Not checked on a real child stepping out (none recorded yet).
3. Crossing intent model: features = position relative to kerb/lane/zebra crossing, body orientation,
   velocity toward road, time near kerb. Start with a gradient-boosted model or small temporal network
   trained on JAAD/PIE plus own labelled clips.
   First version (16 Dec), logged only: `CrossingIntent` (WorldModel), a logistic regression on what our
   tracker gives (distance, sideways offset, sideways speed towards the middle, closing speed, our speed),
   trained on PIE's annotations only (`ida-intent`, MIT; no videos), its boxes turned into metres with
   PIE's calibration. PIE's camera looks 10° *up* (`cam_pitch_deg` −10: horizon 177 px below the centre,
   which the people's boxes confirm). Target: starts crossing in front of the car within 2 s. PIE's test
   sets: AUC 0.77 (sideways speed alone 0.72), AP 0.20 at a 5.5 % base rate (boosted trees: AUC 0.76,
   AP 0.32). On our drives it scored the 6 real pedestrian alerts 0.48–0.71 and the false ones 0.27–0.42,
   but our speed weighs so much that someone walking briskly onto a zebra 20 m ahead at 29 km/h scores
   0.31, so no rule uses it: gating adult cautions at 0.4 would have removed one false alert and risked
   real ones. It is written per person as `int` in tracks.jsonl, to be checked on later drives. JAAD
   annotations are in `data/datasets/intent/JAAD` too (no numeric speed nor calibration: not used).
4. Extra classes: e-scooter riders, trams, wild/farm animals (fine-tune detector).
   First look (15 Dec): today's COCO detector on 715 Open Images photos (validation/test, CC BY) of
   animals, box at least 5 % of the image wide, counted as found when read as any class the app maps to
   `animal`, at the app's 0.25: fox 97 %, pig/boar 87 %, horse 86 %, cattle 79 %, goat 79 %, deer 70 %
   (deer read as sheep or cow, some as elephant). COCO's elephant, zebra and giraffe now map to `animal`
   too: deer 77 %, pig 90 %, cattle 80 %; none of the three is read anywhere on the five drives (about
   8,000 frames, one a second), and the eval is unchanged. Close-up photos, not road views: an animal far
   ahead is harder. Trams stay COCO's `train`. E-scooter riders are read as people: no usable open
   dataset (MicroVision, Chalmers, CC BY-SA, is marked withdrawn / restricted on SND). The sample is in
   `data/datasets/openimages`.
   Decision (15 Dec): no separate animal model for now (it would mainly lift deer and goats, at some heat
   cost); revisit after real drives past animals.
5. Vehicles: cut-in / lane-change detection from lateral motion; turn-signal and brake-light detection
   from rear-lamp crops over time (blink frequency ~1–2 Hz).
   Brake lamps, first version (14 Dec): `IDABrakeLamp` (on/off, 64 px crop of up to 2 central vehicles)
   trained on our own four drives, labels from the centre high-mounted brake lamp by day plus the cars'
   motion (`ida-brakelamp`; plates blurred in each crop). Held-out minutes 93.5 % (on 97 %, off 91 %).
   By day (camera exposure, `EgoState.daylight`), lamps read as off cancel "lead braking": on the four
   drives 9 → 5 lead-braking alerts, the 4 removed all false on the video, none added. No night "on"
   examples yet, so at night the lamps are ignored.
   Turn signals, first version (14 Dec): no model; `AmberMeter` measures the amber share in the left and
   right thirds of each vehicle box (≥ 60 px wide), `TurnSignalDetector` looks for a blink at 1–2.5 Hz
   over 2.5 s (confirmed for 0.5 s, held 1 s). By day only, and not on vehicles coming towards us
   (> 2 m/s). Shown as blinking amber lamps in the 3D view; no alert uses them yet. On the three daytime
   drives 44 episodes; in a video sample about half were real indicators (cars pulling out or turning),
   the rest oncoming cars at low speed and red lamps at dusk.
   Cut-ins, first version (14 Dec): `cut_in` alert ("Carro a entrar") for a vehicle beside our path, under
   20 m ahead, moving into it at ≥ 0.5 m/s (0.25 with its indicator towards us), near side reaching the
   middle within 0.8 s, while we drive straight above 20 km/h; Warning under 0.8 s headway, else Caution.
   Tuned on the four drives: all 6 cut-ins seen on video caught (one at night), 1 clearly false and 2
   unclear in ~2.5 h; no other alert changed. It fires as the car crosses into our lane, not before:
   earlier cost about 10 more false alerts (sideways speed from boxes is noisy). Synthetic `cut-in`
   scenario passes at all heat levels, only just in time.
6. Risk rules: pedestrian entering road (priority for children and crossings), cyclist close ahead,
   animal on road (cut-in: done, see 5; first versions of the others below).
   Pedestrian entering, first version (14 Dec): `pedestrian` alert ("Peão a atravessar") for someone on
   foot whose near side is 0.5–4 m from our path's middle, walking towards it at 0.6–3 m/s, who would be in
   it no later than 0.5 s after we reach them (within 4 s, under 35 m), while we drive straight; Warning if
   we reach them within 2 s. Away from a crossing or stop line (8 m) only someone at the kerb (< 2.5 m)
   moving ≥ 1.2 m/s; not if we already brake enough to stop short. On the four drives 6 alerts: 4 real
   (crowds and zebra crossings), 1 unclear at night; missed a zebra crossing where we were already
   braking. Without the crossing condition 7 of 13 were people walking along the pavement. On a hot phone
   (`--heat serious`) the three on 12 Dec are lost (shorter tracks).
   Synthetic `pedestrian` scenario (14 Dec): 40 km/h, a person waits at the right kerb by a zebra crossing
   and walks across at 1.4 m/s, in the middle of our lane as we reach it; must warn ≥ 1 s before their near
   side reaches our car's side. With the 1 s sideways-speed slope it warned only 0.88 s before (the slope
   lags a sudden start), so people also get a 0.5 s slope, used when faster in the same direction (alone it
   was too noisy on the drives), and the speed cap is 4 m/s (someone hurrying across read 3.3–3.7). Now
   1.28 s at all heat levels. On the four drives 7 alerts: 5 real (one more crowd crossing on 12 Dec), 1
   unclear and 1 false (a "person" on a lit wall at night, a detector ghost); no other alert changed.
   Cyclists and animals, first version (14 Dec): `cyclist` alert ("Ciclista: 1,5 m") for a bicycle with
   someone on it (a riding person's box on it: parked bikes have none), going our way, that we close on
   at ≥ 1 m/s and would reach within 4 s (≤ 60 m), passing less than 1.5 m from our car's side (the
   Código da Estrada minimum for overtaking a cyclist; in our lane counts too), above 15 km/h and not
   turning; Warning under 2 s with less than 0.5 m. `animal` alert ("Animal na estrada") for an animal
   whose distance comes from where it touches the road (a flying bird's box gives none), its near side
   within 1.5 m of our path's middle, or walking into the path by the time we arrive, within 5 s and
   80 m, above 15 km/h; Warning under 2.5 s. The four drives have no real case of either: the nearest
   were a cyclist crossing a junction ahead at 11 km/h, dogs and pigeons on pavements, a bird in the
   sky and a tree at night; both rules stay silent on them (also with `--heat serious`) and no other
   alert changed. Checked on synthetic `cyclist` (60 km/h past a cyclist 0.4 m from our side, alert
   3.4 s before, none for one 1.8 m clear) and `animal` (70 km/h, a dog at the edge of our lane, alert
   3.4 s before, none for one on the verge) at all heat levels. The bicycle size prior was the bike
   plus rider (1.7 m); COCO boxes the bike alone, 1.1 m on the drives, so it is now 1.1 m (the
   distance jumped between the two cues). A real dog is not seen by the detector at 80 m: expect
   alerts from about 40 m.
7. UI: adult/child/animal 3D models, predicted-path ribbons for pedestrians and cutting-in vehicles,
   turn-signal blink on 3D vehicles (done 14 Dec). 3D figures (15 Dec): people get legs, body and a
   head (a child 1.15 m with a bigger head), animals a dog shape.
   Predicted-path ribbons, first version (14 Dec): `RoadScene.predictedPath` gives where a road user
   will be over the next 2 s (people, animals) or 1.5 s (riders, vehicles) at its current speed, over
   the ground (our speed plus its range rate forward, its sideways speed without our turning). Only for
   things moving sideways at ≥ 0.5 m/s within 40 m: people, animals and riders anywhere; vehicles moving
   towards our path from within 4.5 m of it, or that an alert is about. Drawn in the 3D view as a fading
   arrow on the road in the object's colour (one shared mesh, turned and stretched, so nothing is
   built while driving). Checked with an offscreen render (`IDA_RENDER_DIR=<dir> swift test --filter
   RenderSnapshot`); in the Simulator the 3D panel lags the video by seconds, so not judged there.
8. Labelled clips for the done-when checks (tool 15 Dec): `ida-label` (ml/)
   finds moments in a drive's `ida-replay risk` output and cuts a 9–11 s clip of each with the object
   boxed: every alert no label covers yet (real / false alarm), people walking towards our path and
   vehicles going our way moving towards our lane that got no alert (did they enter our lane? mark the
   moment), and vehicles ahead with a turn signal read or moving sideways at ≥ 0.6 m/s for 1.5 s
   (left / right / hazards / none / can't tell). A local page (127.0.0.1 only, raw video) answers them
   with the keyboard; `ida-label write` turns answers into `labels.json` (pedestrians: warn ≥ 1 s
   before entering) and a new `signals` list, which `ida-replay eval` scores against the tracks
   (the track under the labelled box; the same side read within ±1.5 s). The four drives of 10–13 Dec
   give 201 moments in `data/review/label/1215`: 77 alerts, 20 pedestrians, 36 cut-ins, 68 signals.
   Answered 15 Dec (all 201; `ida-replay eval data/sessions --replayed`):
   - Pedestrians entering our lane, marked: 4 (all on 12 Dec, at 3–7 m/s, crossings with a green
     walk light); warned ≥ 1 s before entering on 0 of 4 (one 0.03 s after, one 5 s after, two never:
     their track still put them 3.7 m to the left when they stepped in). 16 people walking towards
     the path stayed out. Pedestrian alerts: 9 real, 18 false alarms labelled (2 still given now,
     e.g. a seated person).
   - Cut-ins marked: 5; warned on 1 (0.19 s after the line), missed 4: slow drifts (0.4–0.9 m/s)
     25–30 m ahead on the motorway, one fast car pulling out at a junction, one pulling away on the
     left. Cut-in alerts: 10 real, 35 false labelled, 4 false still given (mostly us changing lanes).
   - Turn signals: read on 12 of 22 blinking (target 80 %), quiet on 40 of 42 not blinking. "Right"
     reads were right 12 of 13; "left" only 3 of 9 (hazards and no signal read as left). Recall is
     overstated: most blinking cars came up because the app read something.
   Follow-up (15 Dec):
   - Pedestrians: in 3 of the 4 marked entries we were already slowing for them (a zebra at
     35 → 12 km/h; a red light, stopping) and an alert would only nag, so `ida-replay eval` now leaves
     a missed pedestrian warning out when speed fell ≥ 2 m/s over the 3 s before the entry or was
     under 2 m/s (`LabelEvaluator.yielding`). Left: 0 of 1 (894 s, a crowd at a crossing; the person
     was first detected as they stepped in). "Someone at the kerb of a zebra while we don't slow": done
     16 Dec, see below.
   - Cut-ins, rule unchanged. The 4 misses merged 25–30 m ahead at about our speed and became the
     car we followed at 1.1–2.2 s, with no headway or collision alert afterwards: no danger. Catching
     them needs a 3 s horizon and 30–35 m range, which raised the labelled false cut-ins from 4 to
     18–21 of 35; no turn signal was read on any of the 36 cut-in moments, and a car's position
     against our lane line at 25–35 m doesn't separate real from false either. Taking our own drift
     in the lane out (us changing lanes, the remaining false alerts) made it worse with either sign.
     `SessionRiskRunner.run(rules:)` takes other rule settings for sweeps like these.
   - Turn signals, reader unchanged. `data/detections` for the two 10 Dec drives predated the amber
     reader (no `signals` in road.jsonl); with a newer replay (old files kept as `*.old`) and one
     label fixed (13 Dec, 680.9 s was "none" but blinks left) eval reads 16 of 23 blinking (70 %),
     quiet on 39 of 41. Of the rest: a van's lamps sit in the bumper, below the detector's box; a car seen
     at an angle has its lamp 35–45 % across the box, outside the outer third read; two hazards
     were read on one side only as we passed; the rest are faint or glare. A Python port of the
     reader and detector over the labelled windows (13 of 22 as is) found no better setting:
     wider strips (0.4–0.45 of the box) or rows down to the bumper dilute the lamp (8–12 of 22), a
     soft amber score gives 14 of 22. Next step if needed: a small learned per-side lamp
     classifier like `IDABrakeLamp`, which needs more labelled blinking cars than these 22.
   First CX-60 drive (15 Dec, build 60c82d3, 23 min mostly town, camera height measured 1.12 m, phone
   "serious" hot 63 % of the time): recording clean, live vs replay detections agree 96.6 %. 53 moments
   labelled. Real alerts all kept except one cut-in (1012 s, a car entering our lane, no alert); false
   ones still given 21 of 28:
   - Pedestrian crossing ahead (info): real 7 of 7, but false 11 of 11 still given.
   - Stop sign: real 3 of 3; false 4 of 4, at least two of them a stop sign for the side road (traffic
     from the right), not for us.
   - Cut-in: 2 real, 1 kept; false 3 of 8 still given, one on a parked car and one on a "train" box
     (not a vehicle, 1216 s).
   - Collision: the false one (310 s) was on a person box 2 % of the frame wide.
   - Lane departure: one false, while taking an exit to the right.
   - Turn signals: 2 right blinks missed (570.8 s, 572.8 s), quiet on 11 of 11.
   - Pose crops: `face` on 58 % of person frames; no `kid` tracks among 193 people.
   All five drives: should-warn 81 of 95 (3 pedestrian labels left out), 87 false in 16.4 min;
   turn signals 16 of 25 blinking, 50 of 52 quiet. Hot phone (`--heat serious`): 64 of 94, 40 false.
   False alarms (15 Dec): 18 of the 27 false painted-crossing reminders on the five drives were zebras found
   only by the stripe finder (p 0.6, no lane-model edges), mostly at 55–85 km/h. Those now remind only with
   a crossing sign confirmed (`RoadRules.Config.crossingStripesOnly`): false crossings 27 → 9 of 39, real
   still 44 of 45; all false 87 → 68 in 16.4 min; hot phone unchanged (40). STOP reminders unchanged: of
   the 11 false, 5 came from signs 42–45 m away, but a shorter range (40/35/30 m) only delays them (9, 9,
   7 false) and made one real reminder 0.6 s late; signs for the side road stand where ours do (one real
   STOP for us was 1.3 m left of the camera), so telling them apart needs the sign's facing, which the
   classifier doesn't give.
   Speeding (15 Dec): most false speeding alerts were 3–8 km/h over a sign meant for another lane (exit
   or turn lanes, panels contradicted 2–4 s later); you kept your speed, so "already slowing" doesn't
   separate them. The real ones were 11+ km/h over. Tolerance now the Portuguese radar margin, 7 km/h
   up to 100 and 7 % above (was 3 km/h / 5 %): false speeding 13 → 8 of 32, real unchanged; all false
   68 → 62 (hot phone 40 → 34).
   Lane departure (15 Dec): on the real drives every replayed lane-departure alert was false (11; the one
   real drift, 13 Dec 991 s, is missed either way). 8 came while the car turned at 0.03–0.09 rad/s (curves,
   lane changes and exits steered on purpose; a drift barely turns), 3 on a lane read 0.3–2.6 or 6.2 m
   wide. No alert now while turning faster than 0.03 rad/s or on a lane outside 2.8–4.6 m
   (`laneMaxYawRate`, `laneWidth`): false 12 → 2 of 16, the synthetic drift still warns 0.5 s ahead; all
   false 62 → 52 (hot phone 34 → 30).
   STOP signs, second look (15 Dec): a sign facing us has a square box (width / height about 1); one turned
   towards a side road is narrower. Before the false STOP reminders the sign boxes' median aspect was
   0.61–0.91, before the real ones 0.94–1.10 (one 0.75, a sign of ours seen at an angle). `RoadTracker`
   now keeps each sign's mean aspect over its sightings (`SeenSign.aspect`); STOP signs under 0.85 neither
   remind nor arm the STOP-line reminder (`stopMinAspect` in both configs). False STOP 11 → 5 of 27, real
   all 11 kept; all false 52 → 46. 0.87 leaves 3 but the angled real one sits at the edge (lost at 0.88).
   Hot phone (signs read 4/s): false 30 → 29, but that angled sign is lost (real STOP 5 → 4 of 11).
   Cut-ins, third look (15 Dec): of the 7 false still given, one was a "train" box 950 px wide (not a
   vehicle, 1216 s on the CX-60 drive); trains (trams, or misreads) no longer count as cutting in: false
   7 → 6, all false 46 → 45. Two were us changing lanes; skipping cars on the side we drift towards
   (lane-line lateral speed over 0.2–0.5 m/s) removed 2–3 false but lost 2–3 real, since a car cutting in
   hides the line we measure against, so not kept. The other four (a second car right after a real cut-in,
   one placed 11 m to the side when first seen, two slow ones in town) show no common cue.
   Crossing ahead, second look (15 Dec): of the 8 false left, 4 were painted crossings reminded 0.01–0.3 s
   before reaching them, as were 8 of the labelled real ones (the crossing confirmed late; useless either
   way). Decided with the user to drop those: no painted-crossing reminder under 0.5 s before it
   (`crossingMinTime`; 1 s lost most useful ones, which come about 1 s ahead). False 8 → 4 of 39, real
   44 → 40 of 45 (the 4 lost were all that late); all false 45 → 41, should-warn 81 → 77 of 95. Hot phone
   (lane model slower, crossings confirmed later): real 37 → 30, false 3 → 2. The other 4 false are
   crossing signs with no paint, 20–71 m away; their distance and position match the real ones.
   Headway (15 Dec): the false headway alerts were leads measured at about half their distance: at the
   measured range their boxes made them 0.55–1.09 m wide (the real one 1.32 m). No headway alert now for a
   car, truck or bus under 1.2 m wide at its measured distance (`headwayMinWidth`): false 5 → 0 of 9, real
   kept; all false 41 → 36 (hot phone 28 → 25).
   CX-60 calibration checked (15 Dec): fine. Lane widths on straight stretches above 43 km/h, which scale
   with camera height as distances do, read median 3.36 m on the CX-60 drive and 3.42–3.53 m on the CX-5
   ones. Cars 10–30 m ahead read 0.78–0.84 of the distance a 1.8 m width implies on every drive (CX-60
   0.81), so that gap is common to all cars (box or width prior), not the CX-60's mount; a first
   whole-drive comparison that suggested 22 % short on the CX-60 only mixed different distance ranges.
   Lead braking (15 Dec): of the 5 false still given, two were leads 0.74 and 1.06 m "wide" at their
   measured distance (measured too close, as with headway) and one a box scored 0.33. Lead braking now
   needs the same plausible width and a lead score ≥ 0.5 (`leadMinP`): false 5 → 2 of 20 (left: a car
   closing at 4.9 m/s 28 m ahead while we slowed, one 1.26 m wide in a queue); all false 36 → 33 (hot phone
   25 → 24); the synthetic lead-braking and stopped-traffic scenarios still pass.
   Speeding, second look (15 Dec): limit signs had no side check (STOP signs did). The false speeding
   alerts left came from lower limits 7–13 m right of the camera (exit and slip-road panels), the real
   ones from signs 2–5 m out. A sign that lowers the limit now applies only within −2…6 m
   (`lowerLimitSide`, as `ourSide`); raises apply from anywhere, since missing one would itself give
   false alerts. False speeding 8 → 4 of 32, real kept; all false 33 → 29 (hot phone 24 → 18). 8 m:
   6 false.
   Cut-ins, fourth look (15 Dec): the real cut-ins moved in at 0.96–1.57 m/s, three of the six false
   ones at 0.46–0.72 (a car alongside as we closed on it, us edging into a lane). `cutInRate` 0.5 → 0.75:
   false 6 → 3 of 43, real 6 of 12 kept (0.9 loses 2); all false 29 → 26. Hot phone: 18 → 17, but one
   real cut-in lost (5 → 4).
   Turn signals, learned lamp model tried (15 Dec), not kept: a 96 px off/left/right crop classifier
   trained on the LOKI part of TLD (Chai et al. 2024, Hugging Face `ChaiJohn/TLD`, gated; LOKI frames,
   non-commercial; 18k crops, held-out scenes 71 %) and fed to the blink finder in place of the amber
   shares. On the five drives 7 of 25 blinking cars read (amber: 16). TLD labels the signal *state*, so
   the model learned "a car that is signalling", not "lamp lit now": its output is smooth, not blinking,
   and its level barely separates blinking from not (AUC 0.57). TLD-LOKI's frames are 2.5 a second, too
   slow to show a 1.5 Hz blink, so it can't teach blinking at all. The download stays in
   `data/datasets/tld`. Next options: label lamp on/off per frame on our own drives, or a sequence model
   on video at ≥ 10 frames a second.
   Decision (15 Dec): turn signals stay with the amber reader at 16 / 25 (64 %); the ≥ 80 % check is left
   open. No alert uses turn signals yet (the cut-in rule doesn't need them).
   Waiting at a zebra crossing (16 Dec): `pedestrian_waiting` caution ("Peão na passadeira") for someone
   on foot standing at the kerb of a zebra crossing (near side 0.5–4.5 m from our path's middle, within 3 m
   of the crossing's ends, not walking in nor away) that we would reach in 1–4 s at ≥ 15 km/h without
   braking. Someone walking in still gets "Peão a atravessar" instead. The synthetic `pedestrian` scenario
   now expects it ≥ 2.5 s before the bumper reaches the crossing: 3.3 s (2.8 s on a hot phone; the
   stripes are found about 35 m ahead, which sets how early it can be). On the five drives (2.5 h) it
   fires twice: a woman at the kerb by a crossing (plausible) and someone walking along the pavement near
   faint stripes (doubtful); the labelled windows are unchanged. Without the 1 s minimum it also fired
   0.3–0.8 s before three crossings, once at a light green for us. Not checked on a real case yet.

**Done when**
- Crossing-intent: on labelled clips, warns ≥ 1 s before the pedestrian enters the lane in ≥ 80 % of
  cases, with acceptable false alerts (reviewed together).
- Cut-in warnings fire on labelled clips; turn signals detected on ≥ 80 % of clear daytime cases.

---

## M5 — iPad display and alert experience

**Goal:** a clear, glanceable display on the iPad while the iPhone does the work.

**Tasks**
1. Transport: Bonjour discovery + peer-to-peer Wi-Fi; HEVC 720p video stream + world-model and
   alert messages; automatic reconnect.
2. iPad app mode (same app, "Display" role): layout from [UI, UX and 3D](09-ui-ux.md#94-layouts):
   3D scene as main view, AR video and 3D map at the side, HUD and alert rail.
3. iPhone keeps working alone if the iPad disconnects.
4. Alert design review: layout readable in < 1 s, colours for day/night, voice phrases in pt-PT,
   volume and mute rules.
5. Trip summary screen (parked): route on a 3D map with alert markers and replay of key moments.
6. Automatic start: begin when the car moves (speed > 10 km/h) and the phone is on the mount
   (orientation + charging), stop when parked.

**Done when**
- iPad end-to-end latency < 250 ms; reconnects in < 5 s after a drop.
- A full drive needs no touch on either device.

**Progress**

*Link and display (16 Dec 2026).* New `Link` module in DriveKit. The iPhone advertises
`_ida-drive._tcp` over Bonjour from launch (peer-to-peer Wi-Fi allowed, so no router is needed) and
the iPad's "Show the iPhone's drive" screen finds it and connects. Messages are framed over TCP
(type byte, length, payload): hello, a state update per pipeline step (`RoadScene` + alert + phone
status as JSON, ~3 KB), and ping/pong twice a second. The ping/pong estimates the phone's clock the
way NTP does (shortest round trip wins), so the iPad shows how old each state is: the camera
frame's host time on the phone → arrival on the iPad. With no data for 2.5 s the iPad drops the
link and reconnects; state updates are skipped (never queued) when the network falls behind. The
phone never waits for the iPad. Display layout follows §9.4 (HUD · 3D scene · video and map ·
alert rail with recent alerts); the video panel is a placeholder until the video step.
Checked: 8 tests over loopback (framing split and joined, corrupt streams, clock estimate, a display
receiving 20 states in order, reconnect after the phone restarts in 0.5 s); two Simulators (iPhone
replaying a demo drive, iPad showing scene, speed limit and the speeding alert, then the iPhone app
killed and relaunched: the iPad showed "reconnecting" and came back by itself). Not yet measured
on the devices: latency and reconnect time over peer-to-peer Wi-Fi.

*Video (16 Dec 2026).* The phone encodes the camera at 1280×720 with the hardware encoder (HEVC,
H.264 if HEVC is missing; real-time, no B-frames, a keyframe every second, 2.5 Mbit/s) and sends
each frame on the same link with its camera host time. The encoder only exists while an iPad is
connected, drops a frame rather than queue when busy, and runs at 15 fps when the phone is hot
("serious"). On the link, a display gets video only from a keyframe on: when it joins, or after a
frame was skipped because more than 128 KB (~0.4 s) was still unsent; either case asks the encoder
for a keyframe at once. The iPad hands the compressed frames to `AVSampleBufferDisplayLayer` (it
decodes on the hardware decoder and shows each frame on arrival) and draws the AR overlay on top,
using the camera intrinsics sent with the status. Replay sends video too, so two Simulators show
it. Checked: 3 more tests (encode → frame → decode at 1280×720; a lost frame or a late join waits
for the next keyframe; a display gets video starting at a keyframe); Simulators: video and overlay
on the iPad at 22–29 ms from frame to arrival (same Mac, so this is encode + send + decode, without
Wi-Fi). Not yet measured on the devices.

*Alert design review (16 Dec 2026).* Pill text was white on the severity colour, 1.6–3.4 : 1
contrast at night (Caution yellow worst); it is now dark on the night colours and dark or white by
day, chosen per level for ≥ 4.5 : 1, on a nearly opaque pill. Caution and Warning were 16° apart in
hue and now 27° (yellower Caution, redder Warning). The detail shows the distance only (no
seconds-to-collision next to it), and the longest titles were shortened ("Carro a travar",
"Ciclista · 1,5 m"). Voice: each kind has its own short pt-PT phrase naming what to look at
("Peão", "Criança", "Ciclista", "Sinal vermelho", "Trave!"), separate from the screen text, and it
is now spoken for Warning too (after the tones; a Warning never cuts off speech in progress, a
Critical does). Speeding and the crossing notice stay tones-only or silent. Mute silences
everything except Critical and lasts for the drive; iOS doesn't let an app set the volume, so the
recorder shows a chip when the media volume is below 30 %. The iPad follows the phone between the
day and night themes (the phone sends its daylight reading) and stays silent. Checked in the
Simulator: all four levels in both themes (`-fake-camera` now cycles through them, `-fake-day`
forces day colours). Not yet heard in the car: whether the voice is loud and clear enough over road
noise, and whether Warning speech is too frequent on a real drive.

*Trip summary (16 Dec 2026).* `TripSummary` (Risk) reads a session into distance (GPS fixes better
than 30 m, jumps over 250 km/h dropped), moving time, average and top speed, the route thinned to
one point every 10 m, and the moments: each alert once at its highest level, with where it
happened, plus hard braking (≥ 0.3 g from the motion log). Alerts come from `alerts.jsonl` when the
live pipeline ran (`tracks.jsonl` not empty), else from the pipeline run again over the saved
detections (demo drives). Key moments (Warning, Critical, hard braking) less than 4 s apart are one
episode, so "Atenção à frente" then "Trave!" for the same car is one row. The screen opens when a
recording stops and from Sessions (replay is one tap further, top right): route on the 3D map with
a marker per episode, figures, counts, and the list; a row's play button opens the replay 5 s
before the moment. `ida-replay summary <session>` prints the same. Checked: 4 tests (distance
against speed × time, recorded alerts preferred over a rerun, escalation kept, episodes); the 15 Dec
drive (23 min, 11.5 km) summarised in about 2 s in the Simulator, with 13 key moments (12 Warnings, 1 hard braking) in 12 episodes;
the summary opening after a Simulator recording. Not yet tried on the phone after a real drive.

*Automatic start (16 Dec 2026).* `AutoRecorder` (DriveCore) decides once a second from GPS speed,
camera pitch/roll from gravity and the charging state. On the mount = landscape with the camera
within 25° of level and 20° of upright, and charging. Starts after 3 s on the mount above 10 km/h.
Stops after 3 min standing (below 2 km/h), after 15 s standing with the charger cut (the ignition
cuts USB power in most cars), or 10 s off the mount while slow; losing power while moving or GPS in
a tunnel doesn't stop it. A recording the driver stops by hand doesn't restart until the car has
stood still. The recorder's new Auto button (kept between launches) turns it on; while on, the
screen doesn't lock and a chip says what it waits for, or "stops in 2:41 if parked". When it stops,
the trip summary opens; driving off again closes it and starts a new recording. iOS doesn't let an
app use the camera from the background, so IDA has to be open: the new "Start drive" action in
Shortcuts opens it straight into the recorder with Auto on (iPhone) or into the drive display
(iPad), for an automation such as "when the iPhone connects to the car's Bluetooth", set to run
without asking. The iPad also has "Open it when IDA starts". Checked: 7 tests (red light, parking,
ignition off, loose cable, phone in a pocket, tunnel, manual stop); in the Simulator with a simulated
GPS route: recording started 3 s after reaching 50 km/h, the countdown showed when the car stood,
and it stopped after 3 min and showed the trip summary; the iPad opened the display at launch and
connected. Fixed on the way: the trip summary's average speed counted GPS jumps while standing.
Not yet tried: the shortcut itself (Shortcuts can't be driven from the command line) and anything on
the devices.

---

## M6 — Hardening and evaluation

**Goal:** reliable enough for everyday use.

**Tasks**
1. Thermal-aware scheduler (model frequency and pausing 3D done early, after the first drives): reduce model frequency / resolution and 3D quality (frame rate, shadows,
   object count) by thermal state; summer test drive.
2. Model optimisation: 8-bit palettisation, input sizes, compare Neural Engine time in Xcode's Core ML
   performance report.
3. Evaluation suite: fixed Portuguese test drives (day, night, rain, town, motorway); per-class
   detection metrics; alert precision/recall on event clips; one command produces a report.
4. False-alert review tool: list every alert from a drive with its clip for quick labelling. (First version:
   `ida-label`, M4 task 8.)
5. Crash and error logging, storage clean-up of old sessions.

**Done when**
- 1-hour winter drive, in one go, without the pipeline stopping: phone charging and recording, no
  detection or camera stall in Device › Diagnostics, no memory warning, detection held at the rate the
  heat allows, memory growing less than 50 MB from minute 20 to minute 60, and the video (over 4 GB)
  playing to the end with as many frames as `frames.jsonl`.
- Every alert check also passes replayed at the hot rates (`ida-replay report`, "Phone, hot" column).
- Evaluation report generated by one command and saved per model version.

The plan first asked for a 2-hour summer drive, since sun on the windscreen is the worst heat. Decided on
17 Dec 2026 to close M6 on a winter drive instead, so M7 needn't wait until June; the summer drive is in
the [device test backlog](#device-test-backlog). Winter still tests heat from the phone's own work: the
December drives reached thermal state "serious" after 10–16 min.

Shortened from 2 hours to 1 hour on 17 Dec 2026, since 2 hours in one go is hard to fit in. What an hour
still shows: about 45 min at the hot rates (heat settles by 10–16 min), about 40 min of memory after its
warm-up (in the soak it rose for ~20 min, then stayed flat), and a video file past 4 GB. What it gives
up: a fault that comes once every hour and a half or so. The 130-min Simulator soak covers part of that
(no stall, no growth across drives) but without the Neural Engine and the camera; longer trips are then
checked in everyday use (backlog).

**Progress**

*Evaluation report (16 Dec 2026, task 3).* `ida-replay report` runs the whole evaluation three times —
every frame, at the phone's analysis rates when cool, and when hot ("serious") — and writes
`report.md` and `report.json` to `data/reports/<date>_<model set>`. The model set is a hash of every
model's weights; `ida-replay detect` now writes `models.json` next to its output, so the report names
drives whose replayed detections came from other models. Results are split by conditions (day/night
from the camera's exposure, speed band from GPS, and tags the sensors can't tell, added with
`ida-label tag <session> --tags rain`), by alert kind, and per object class (detections per frame,
median confidence, track life, share of tracks under 0.5 s: stability figures, since there are no
hand-drawn boxes for precision and recall). Each report is compared with the previous one. The
scoring moved into `Evaluator` (Risk), shared with `eval`; warnings more than 10 s after the event
no longer count as warning times (a later, unrelated alert of the same kind gave the "−556 s").
First report (`data/reports/2026-12-16T1515_7b35aad0`, 5 real drives of 134 min re-detected with
the app's models, 9 synthetic; 90 s to make):

| | Every frame | Phone, cool | Phone, hot |
|---|---|---|---|
| Should warn, early enough | 80 / 95 (84 %) | 68 / 94 (72 %) | 58 / 94 (62 %) |
| False alerts per 30 min (target < 1) | 42.1 | 42.1 | 27.5 |
| Turn signals read (target ≥ 80 %) | 64 % | 60 % | 56 % |

The 84 % quoted since M3 is the every-frame figure; on the phone the sign rules lose most (STOP
signs 11 → 9 → 4 of 11, crossings 40 → 32 → 30 of 45), because signs are read 4 times a second cool and
2 hot. Loosening how sightings are matched into one sign changed nothing, so the next step is to read
signs more often when one is in view, or to confirm a sign from fewer sightings when its box is large.
False alerts are worst at 60–90 km/h (92 per 30 min, from 2.9 min of normal driving) and in daylight;
there is no labelled motorway (> 90 km/h) or rain yet.

*Signs and road reminders at the phone's rates (16 Dec 2026).* Tracing the misses in the first
report found three causes, none of them the sign tracker:
- Replay thinned sign readings wrongly. `detect --road` reads signs on one frame in six; replay at a
  phone's rate skipped frames for the detector and dropped any sign reading on them, so a hot run saw
  signs only when the two cadences lined up. The phone reads signs on frames the detector analyses,
  so replay now hands a skipped reading to the next analysed frame (`SessionRiskRunner`).
- Red-light, STOP and crossing reminders waited 0.25 s on top of inputs their trackers had already
  confirmed; at the phone's rates a crossing found late (9 m ahead at 35 km/h) was past the 0.5 s
  "too late" cut before the wait ended. Now 0.1 s (`AlertEngine.Config.roadPersist`); 0 added two
  false alerts.
- Hot, the lane model runs 5 times a second, and a stop line found in only some reads was dropped
  before its second sighting. Unconfirmed markings are now held for 6 lane reads or 0.6 s, whichever
  is longer (`MarkingTracker.Config.holdReads`).

| Should warn, early enough | Every frame | Phone, cool | Phone, hot |
|---|---|---|---|
| First report | 80 / 95 | 68 / 94 (72 %) | 58 / 94 (62 %) |
| Now (`data/reports/2026-12-16T1856_7b35aad0`) | 79 / 95 | 75 / 94 (80 %) | 68 / 94 (72 %) |

Warnings also come 0.15 s earlier. False alerts per 30 min, cool: 42.1 → 45.8. The difference is two
crossing reminders that replay used to drop and the phone gives (the every-frame figure is
unchanged). The every-frame run loses one STOP label (10 Dec, 49 s): the reminder for a queue creeping
to the STOP now comes 0.3 s before the label's window opens. Hot STOP reminders are 6 of 11 (cool 10):
in town below 30 km/h they depend on the stop line, read 5 times a second hot. Not changed:
lane-departure false alerts at 60–90 km/h (4 of the 9 there) are lane changes and an exit, with
drifts of 0.3–0.9 m/s, and the one real departure drifted as fast. Telling them apart needs the
indicator or more labelled drifts.

*False alerts and misses that are left (17 Dec 2026).* At the cool rates 25 of the ~250 alerts marked
wrong still fire: cut-in 5, crossing reminder 4, speeding 4, lane departure 4, STOP 3, pedestrian 2, red
light, headway and collision 1 each. Each is a reading the rules can't tell from a real one: a limit or
STOP sign for an exit or the side road (the speeding ones come 2 s after a 40 or 60 sign is read, as
real ones do), speed-camera signs read as STOP, a seated person, our own lane changes and exits. What
was tried and not kept, each scored at every frame / cool / hot:
- crossing reminders capped by distance: the right ones also start at 40–64 m, the wrong ones at 18–73;
- our own drift in the lane (lane tracker) taken out of a car's sideways speed for cut-ins: −2 warned,
  no false alert removed; with the other sign +1 warned, +4 false (the drift reading is too noisy);
- cut-ins up to 30 m (3 of the 7 missed cut-ins were 26–30 m ahead at 70–83 km/h): no cut-in gained,
  +2 to +5 false;
- cut-in horizon 0.8 → 1.2 s (cars flagged in our path before they qualify): +1 warned, +4 false.

Of the 19 misses (cool), 6 are less than 1.6 s late. Four of their labels had been placed 1.00 s after the
old alert, so they were re-marked by eye on 17 Dec (`ida-label retime`, set `late6`): when the vehicle or
person crossed our lane's line, or the last moment a reminder still helps. Every new mark is still before
today's alert, so all six are real misses, late by 0.3–1.5 s:

| Drive | Kind | Was | Marked | Alert (cool) |
|---|---|---|---|---|
| 10 Dec 17:56 | cut-in | 410.12 | 409.95 | 0.33 s late |
| 10 Dec 17:56 | crossing | 890.19 | 890.58 | 0.94 s late |
| 12 Dec | pedestrian (needs 1 s before) | 894.02 | 894.41 | 0.36 s before |
| 12 Dec | speeding | 2246.72 | 2245.57 | 1.45 s late |
| 12 Dec | headway | 2362.39 | 2362.77 | 0.55 s late |
| 13 Dec | crossing | 1545.70 | 1546.38 | 0.89 s late |

The totals don't change (79/95 every frame, 75/94 cool, 69/94 hot). Besides those 6, 6 crossing/STOP reminders come much later or not at all
(markings or signs not confirmed in time); 7 are cut-ins. The cut-in rule sits at the trade-off found on
15 Dec. Lane changes and exits need our own indicator, from the car (M7–M8).

*Soak test in the Simulator (17 Dec 2026).* `-soak 130` replayed the five real drives in a loop for 130 min
(detector re-run on every drive). Memory rises within a drive (about 460–520 MB at its start, up to 590–670 MB
by its end) and falls back at each drive switch, so nothing builds up across drives. Detection held about 5 a
second (CPU only, shared with other work), p95 latency 220–255 ms throughout, thermal stayed nominal and
Diagnostics logged no stall or memory warning. The run ended in a crash of the soak code itself (its last sample
and its end called each other), fixed and checked with a 1-min run. What the Simulator can't show: the Neural
Engine, heat and the camera; that is the 1-hour winter drive.

*Memory in the drive log (17 Dec 2026).* `perf.jsonl` now also holds `memory_mb` (the app's footprint) and
`memory_available_mb` (room left under iOS's limit), once a second. `ida-replay check` prints rates, latency,
memory and heat per 10 min and warns about holes in the perf log, detection below 75 % of its target for over a
minute, memory growth over 50 MB after the first 20 min, and less than 200 MB left. On the 12 Dec drive it finds the four 9–10 s
panel-swap freezes. The [long-drive checklist](10-post-drive-checklist.md) lists what to run after the 1-hour drive.

*Freeze at the start of a recording (18 Dec 2026).* A 2-min indoor recording, the first on iOS 27.3, held one
frame and then nothing for 6.3 s: camera, detection and screen all stopped. First guess: the video encoder, started
by the first frame on the camera's queue. Four more recordings point to Xcode's debugger instead:

| Recording | Build | Started from | Stall |
|---|---|---|---|
| 10:07 | 782b0ee | Xcode, first recording of the run | 6.3 s, in the video |
| 10:28 | 782b0ee | home screen | none |
| 10:29, iPad | 782b0ee | home screen | none |
| 10:33 | ac8135f | Xcode, first recording of the run | 9.1 s, before the video starts |
| 10:35, iPad | ac8135f | Xcode, second recording of the run | none |

In both stalls one detection also took 5–8 s, so the whole app was held, not only the encoder. Likely reason: the
first recording loads the video frameworks, and the debugger pauses the app while it reads their symbols. Not ruled
out: the first recording after any install is slow. Either way a drive started from the home screen, after one test
recording, is clear of it. A further test recording opened from the home screen left nothing in Diagnostics. The changes made on the first guess stay, as they hold for any slow encoder:
`SessionRecorder.prepare` starts it before the recording goes live, frames are written on a queue of their own (at
most 4 waiting, the rest counted as skipped), and `CameraSource.stats` never waits and reads 0 fps when the camera
stops, so the "Camera stopped" entry can fire on a phone. Diagnostics notes an encoder start or a write over 0.5 s.

*Model optimisation (16 Dec 2026, task 2).* `ida-optimize-models` writes 8-bit palettised copies of the
app's models to `models/optimized/w8` (the detectors' network is compressed and their
non-maximum-suppression step kept). Every model is about half the size (detectors 19.1 → 9.7 MB).
`ida-replay bench` times each model on the Mac (Neural Engine allowed): 8-bit changes speed by 0–7 %,
as expected, since the Neural Engine expands the weights as it reads them; the gain is memory moved
per prediction, which may help heat but needs measuring on the phone. `ida-replay compare` puts two
detection runs of a drive side by side. On the 15 Dec drive (41,741 frames, every model 8-bit
against the originals): 99.0 % of objects agree (IoU 0.99; 95–99 % per class), sign, light and brake-lamp
reads are within 1–2 %, and the alerts are the same at the phone's cool rates (8 of 12 warned early,
4 false); hot, one warning of 12 is lost. Close enough to try on the phone, not yet a reason to
switch: the app keeps its models until the size gain shows as less heat.
The sign detector is the most expensive model per frame (8.7 ms on the Mac against 2.1 for the object
detector: it reads 1280×736 to keep 20-pixel signs). Cropping it to where signs appear, as was done
for lanes, was tried next (16 Dec): on the real drives the lowest sign's bottom edge is at 0.61 of the
frame height (p99; p99.9 0.69, every STOP ≤ 0.60), so `ida-signs export-detector --export-height 480
--out ../models/optimized/crop480/IDASignDetector.mlpackage` reads the top 1280×480 and `SignDetector`
sets Vision's region of interest to the band the model's input aspect gives (the full 1280×736 model gets
the whole frame, so nothing changes for it). Vision returns that model's boxes relative to the region,
so they are mapped back (y and height × band). On the Mac: 8.1 → 4.9 ms (−40 %). On the 15 Dec drive
94 % of sign reads agree and the alerts are identical at all three rates; on all five labelled drives:

| | Every frame | Phone, cool | Phone, hot |
|---|---|---|---|
| Full 1280×736 | 79/95, 42.1 false/30 min | 75/94, 45.8 | 68/94, 31.1 |
| Cropped 1280×480 | 79/95, 40.3 | 75/94, 45.8 | 69/94, 32.9 |

No loss, so the app now uses the cropped one (16 Dec; report `2026-12-16T2130_52284f7f`, no replay stale); the full model is kept in
`models/optimized/full736` and its replays in `data/detections-full736`. `ida-replay` now hashes a
symlinked model package by its target (a scratch model set of links hashed as empty before).
Not done: input-size changes for the object detector, and Xcode's Core ML performance report on the
phone (needs the device).

*3D quality by heat (16 Dec 2026, task 1).* `SceneQuality` (DriveUI): from "fair" the 3D view draws
the simple built car instead of the bought model, path arrows only on road users being alerted on,
and at most 8 objects (alerted ones and the lead first, then the nearest). The recorder uses the
phone's heat (the small panels still pause at "serious"); the iPad uses its own and keeps the 3D view.
The scene has no shadow-casting lights and SwiftUI's `RealityView` has no frame-rate setting, so
those two levers don't apply. Checked: a test, and the offscreen render at both levels. The saving
on the phone is not measured.

*Diagnostics and storage (16 Dec 2026, task 5).* The app keeps a diagnostics log in
Documents/Diagnostics (Device › Diagnostics, also in the Files app): errors, a note when detection or
the camera delivers nothing for 3 s while recording (and how long until it came back), heat changes
and memory warnings, each with the session, heat and battery; and Apple's crash, hang and CPU/disk
exception reports through MetricKit, which iOS delivers on the next launch. For the long drive this
shows whether the pipeline ever stopped. Sessions › Free space shows the space left and a clean-up
rule (`SessionCleanup`, DriveCore): drives older than 30 days go, then the oldest (demo drives first)
while less than 12 GB is free; drives marked Keep (new action on each drive) and drives from the last
24 hours are never touched. It lists what would go and deletes only on the button and a
confirmation; "Clean up automatically" (off by default) runs it at launch and after each drive.
Checked: tests for the rule; both screens and Keep in the Simulator. Not checked: a stall or a crash
report arriving (needs the phone).

*Alert review (task 4).* `ida-label` already lists every alert of a drive with its clip; it gained
`tag` for conditions.

---

## M7 — OBD connection (CX-5)

**Goal:** read live car data reliably. Details in [OBD integration](06-obd-integration.md).

**Tasks**
1. `OBD` module: ExternalAccessory session, ELM327/STN command layer, initialisation, protocol
   detection, reconnect.
2. Supported-PID discovery on the CX-5; poll schedule (speed and RPM fast, temperatures slow).
3. Add `obd.jsonl` to recordings; OBD panel in the app.
4. Explore Mazda-specific (mode 22) signals: brake, steering angle, gear, turn signals; document what
   the CX-5 answers.

**Done when**
- Speed and RPM at ≥ 5 Hz each, stable for a full drive, reconnecting after engine restart.
- List of available signals for the CX-5 documented.

---

## M8 — Car-data features and other cars

**Goal:** use the car's data to make the assistant smarter.

**Tasks**
1. Fuse OBD speed into the ego state (replaces GPS speed; works in tunnels).
2. Driver reaction: did the driver brake/lift after a warning? Use it to tune alert timing.
3. Following distance using exact speed; smoother speeding alerts.
4. Turn-signal and brake data (if available) to suppress lane-departure alerts when signalling.
5. Trip log: distance, speeds, harsh braking/acceleration, alerts per trip; fault code reading.
6. Car profiles for CX-60 (10/2025), MX-5 ND (2016) and Škoda Kodiaq (2025, profile and 3D model added
   Dec 2026) and Mitsubishi Pajero (1998, profile and built 3D car from photos, Dec 2026; camera height
   1.62 m is a guess): mount calibration + OBD signal discovery.

**Done when**
- OBD-fused speed used whenever connected; GPS fallback works.
- CX-60, MX-5, Kodiaq and Pajero profiles calibrated and their OBD signals documented.

---

## Proposed — Apple Watch companion

Idea of 18 Dec 2026 (Apple Watch Ultra 4). Not scheduled: after M6, and only when asked for. The watch would be an
extra channel, never the only way an alert reaches the driver, and it analyses nothing.

**Tasks**
1. Delay test first: a bare watch app that taps the wrist when the iPhone tells it to (WatchConnectivity), kept
   awake by a workout session that the iPhone starts with the recording (needs Health permission). Measure the
   delay over a few hundred messages, wrist down, and the watch battery used in an hour.
2. "Mark this moment": the double-tap gesture saves a time mark in the recording, for `ida-label` to turn into
   review clips (false, missed or interesting alerts). The watch records the time itself, converted to the iPhone's
   host clock, so a slow message doesn't matter. Needs a new stream in the session format (Swift and Python).
3. Wrist alerts, only if the delay test passes: the two most serious levels, each with its own pattern, and none
   when the message arrives too late to help.
4. Maybe later: heart rate in the recording, as a hint for moments to review.

**Left out:** drowsiness detection (heart rate and wrist movement aren't reliable enough), steering from the wrist
(the iPhone's gyroscope gives the yaw rate), crash detection (Apple's covers it), any drive view on the watch
(draws the eyes off the road).

**Done when**
- Delay test: 95 % of taps start within 0.3 s of the alert; otherwise only the moment marks are built.
- A mark made in a drive shows up as a review clip at the right moment (± 0.5 s).
