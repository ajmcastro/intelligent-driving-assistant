# 5. Models, training and evaluation

This is the technical reference for every model IDA runs: what each one does, its architecture and
input, its training data, how it was evaluated, and what it costs on the phone. It describes the
system **as built** (M0–M4, December 2026). The day-by-day reasoning behind each choice, including
experiments that were tried and dropped, is kept in the [roadmap](04-roadmap.md).

All training runs locally on an M4 Max MacBook (PyTorch on the Apple GPU through `mps`, 64 GB RAM);
there is no cloud GPU. Models are exported to Core ML (`.mlpackage`) and run on the iPhone's Neural
Engine through Apple's Vision framework.

## 5.1 Overview

```mermaid
flowchart LR
    F[Camera frame<br/>1920×1080] --> D[Object detector<br/>YOLO11s COCO]
    F --> L[Lane segmenter<br/>TwinLiteNet]
    F --> SD[Sign detector<br/>YOLO11s, 1 class]
    D -- traffic light boxes --> LS[Light state CNN]
    LS --> LA[Light arrow CNN]
    SD -- sign boxes --> SC[Sign classifier CNN]
    D -- vehicle boxes --> BL[Brake-lamp CNN]
    D -- vehicle boxes --> AM[Amber meter<br/>no model]
    D -- person boxes --> P[Vision body pose]
    L --> ME[Marking extractor<br/>no model]
```

Two patterns repeat:

- **Detect, then read the crop.** A detector finds the object; a small classifier reads a square crop
  of it. This keeps the detectors generic (COCO, or one "sign" class) and lets each classifier be
  trained on data that only exists as crops (European traffic lights, German signs).
- **Learn the hard part, compute the rest.** Distance, speed, lane geometry, zebra crossings, turn
  signals, child detection and crossing intent are geometry or hand-built features on top of the
  networks, so they can be tested exactly and tuned on few real drives.

| Model (app name) | Task | Architecture | Input | Training data | Key result | Licence of weights / data |
|---|---|---|---|---|---|---|
| `IDAObjectDetector` | Road users, traffic lights, stop signs | YOLO11s (Ultralytics), pretrained, NMS in the model | 640×384 | COCO (not retrained) | COCO mAP50-95 47 % (published) | AGPL-3.0 |
| `IDALaneSegmenter` | Lane lines + drivable area masks | TwinLiteNet, 0.4 M params, ESPNet-style | bottom 272 rows of 640×360 | BDD100K (pretrained) | 4.4 ms on M4 Neural Engine | MIT |
| `IDASignDetector` | Any traffic sign (1 class) | YOLO11s fine-tuned | top 1280×480 of the frame (`--export-height 480`; was 1280×736: −40 % time, same alerts) | MTSD + BDD100K signs | val P 0.85, R 0.70, mAP50 0.78 | AGPL-3.0 / CC BY-NC-SA |
| `IDASignClassifier` | 30 Portuguese sign types + `other` | 6-conv CNN | 48×48 crop | MTSD crops, GTSRB, rendered Portuguese signs | val accuracy 98.7 % | non-commercial data |
| `IDALightState` | red / yellow / green / off | 6-conv CNN | 32×32 crop | BDD100K + ATLAS | red recall 97 % (ATLAS), 91 % (BDD100K) | non-commercial data |
| `IDALightArrow` | circle / left / right / straight / straight+left / straight+right | 6-conv CNN | 64×64 crop | ATLAS | 92 % right on lights ≥ 28 px | CC BY-NC-SA 4.0 |
| `IDABrakeLamp` | lead car's brake lamps on / off | 6-conv CNN | 64×64 crop | own drives, self-labelled | 93.5 % on held-out minutes | own data |
| Plate detector | Number plates (anonymisation) | YOLO11 | 640 px, whole frame + 6 tiles | international plates (pretrained) | 126 of 130 vehicle frames covered | AGPL-3.0 |
| Vision faces / body pose | Faces (anonymisation), person keypoints | Apple built-in | — | — | — | Apple |
| `CrossingIntent` | Will this person step in front of us within 2 s? | Logistic regression on 5 track features | — | PIE annotations | test AUC 0.77 | MIT (annotations) |

Model files are git-ignored (`models/`, `App/IDA/Models/`) and rebuilt by the commands in
[`models/README.md`](../models/README.md) and `CLAUDE.md`. Several weights and datasets are
**non-commercial** (AGPL, CC BY-NC-SA, research-only): fine for this personal project, not for a
product.

## 5.2 How the app runs a model

- **Core ML through Vision.** Each `.mlpackage` takes an image input, so Vision scales and crops the
  camera's pixel buffer itself (no copy into a tensor). Classifiers are `VNCoreMLRequest`s on a
  region of interest; detectors return boxes in normalised image coordinates.
- **Confidence.** Vision reports two numbers per classification; only `observation.confidence` is
  calibrated. The label list's `confidence` is renormalised to sum to 1, so a 0.25 guess reads as
  0.99. (Recordings made before commit `570af10` carry the wrong field and are re-read with
  `ida-replay detect --road`.)
- **Float32 outputs for raw tensors.** The lane model's masks are read as raw arrays. In the iOS
  Simulator, Float16 multi-array outputs come back as zeros, so the export declares Float32 outputs
  (the network itself still computes in fp16).
- **Latest frame only.** `PerceptionEngine` drops frames while a model is busy: freshness matters
  more than completeness. The same engine runs live on the phone and in replay on the Mac, so
  replayed results match live ones (96.6 % detection agreement on a 23-minute drive).
- **Heat budget.** `AnalysisRates` sets how often each model runs from the phone's thermal state:

  | Thermal state | Detector /s | Lanes /s | Signs and lights /s |
  |---|---|---|---|
  | nominal | 20 | 10 | 4 |
  | fair | 20 | 7.5 | 3 |
  | serious | 15 | 5 | 2 |
  | critical | 10 | 3 | 1 |

  On a 23-minute town drive the phone was "serious" 63 % of the time, so every rule is also tested
  with `ida-replay eval --heat serious`.

## 5.3 The models

### Object detector — YOLO11s (COCO)

- **What:** person, bicycle, car, motorcycle, bus, truck, train (trams look like trains to COCO),
  traffic light, stop sign and animals (bird, cat, dog, horse, sheep, cow, bear, plus elephant,
  zebra and giraffe, which is how COCO tends to read deer and boar). The app maps them to
  `ObjectClass` in `DriveCore`.
- **Why not retrained:** COCO already covers the classes; the work went into geometry and rules.
  A landscape 640×384 input wastes far less of a 16:9 frame than 640×640 and is faster.
- **Checked:** animals on 715 Open Images photos at the app's 0.25 threshold: fox 97 %, pig 90 %,
  horse 86 %, cattle 80 %, goat 80 %, deer 77 %. E-scooter riders are read as people (no usable open
  dataset to do better).
- **Build:** `uv run --extra export ida-export-detector` (`ml/src/ida_ml/detector.py`).

### Lane segmenter — TwinLiteNet

- **What:** two per-pixel probability maps, lane lines and drivable area.
- **Input trick:** the phone sees lanes only from 42 % of the image height down, so the network gets
  the bottom 272 rows of a 640×360 image at the original scale: a third less work (4.4 vs 6.7 ms).
  Shrinking the whole image instead lost many lane pixels; the network is sensitive to scale.
- **After the network:** `LaneExtractor` fits polylines to the mask; `LaneTracker` (world model)
  turns them into lines in metres with the camera geometry; `MarkingExtractor` finds zebra crossings
  and stop lines as transverse lines in the mask plus evenly spaced bright bars in the luma image
  (on 400 BDD100K images: crossing recall 0.65, 0.73 for crossings ahead, 1 % false positives).
- **Build:** `ida-export-lanes` (`lanes.py`, weights from the TwinLiteNet repo, MIT).

### Traffic signs — detector + classifier

- **Detector:** YOLO11s fine-tuned with a single class `sign` at 1280 px (signs are small), 60
  epochs on the Mapillary Traffic Sign Dataset plus BDD100K sign boxes. Validation: precision 0.85,
  recall 0.70, mAP50 0.78, mAP50-95 0.56. Recall counts every tiny distant sign, which the app
  doesn't need.
- **Classifier:** the Portuguese classes the rules act on (`SIGN_CLASSES` in `signs.py`): speed
  limits 20–120, end of limit, end of all restrictions, STOP, give way, no entry, no overtaking and
  its end, priority road and its end, roundabout, pedestrian crossing, children, traffic signals
  ahead, road works, town entry/exit panels, motorway/expressway and their ends, and `other`.
  Training crops: MTSD (mapped by regular expressions on its label names), GTSRB (German signs
  follow the same Vienna Convention designs) and Portuguese sign artwork rendered by the script for
  classes no dataset has (town panels, `H24`–`H27`). Validation accuracy 98.7 %, weakest class
  roundabout 93 %; the six panel classes 0.81–1.0.
- **After the networks:** `RoadTracker` confirms a sign after repeated reads, keeps the current
  limit, ends it at town exits and junctions, and falls back to road-type defaults (town 50, rural
  90, expressway 100, motorway 120, shown as "assumed").
- **Build:** `ida-signs report | yolo | train-detector | export-detector | crops | train-classifier`.

### Traffic lights — state + arrow

- **State:** red / yellow / green / off on a 32×32 crop (box plus 25 % margin). BDD100K's US lights
  alone read many German reds as yellow (they look orange on that camera); adding ATLAS (German,
  CC BY-NC-SA) fixed it: red recall on the ATLAS test split 64 % → 97 %, BDD100K unchanged (red 91 %,
  green 97 %, off 90 %, yellow only 58 %).
- **Arrow:** circle / left / right / straight / straight+left / straight+right on a 64×64 crop
  (32 px blurred the arrow away), lights ≥ 28 px only. ATLAS test split: 92 % right; 78 % of reads
  are sure (p ≥ 0.7) and 98.5 % of those are right.
- **After the networks:** `RoadTracker` picks the light for going straight on in the central band,
  votes greens against reds over 1.5 s, treats lights read far more often as turn arrows than as
  discs as turn arrows, rejects lamps too low to be traffic lights (at night: less than 1 m above the
  horizon) and anything the sign model reads as a sign.
- **Build:** `ida-train-lights crops | atlas | train | report`, `ida-train-arrows crops | train | report`.

### Brake lamps — trained on our own drives

- **Labels without hand labelling:** in daylight, the centre high-mounted brake lamp of the car ahead
  is either clearly lit against that car's own quiet level while it slows or stops (**on**), or dark
  while both cars cruise (**off**). At night, steady cruising gives "off" crops with tail lights lit.
  Anything ambiguous is left out. Plates are blurred in each crop (`--blur-plates`).
- **Model:** 64×64 crop of up to two central vehicles; validation holds out every fourth minute of
  each drive: 93.5 % (on 97 %, off 91 %).
- **Use:** by day, lamps read as off cancel "lead vehicle braking" (9 → 5 alerts on four drives, all
  four removed were false). At night it is ignored: there are no night "on" examples yet.
- **Build:** `ida-brakelamp crops | sheet | train` (`brakelamp.py`).

### Turn signals — no model

`AmberMeter` measures the share of amber pixels in the outer thirds of each vehicle box (≥ 60 px
wide) and `TurnSignalDetector` looks for a blink at 1–2.5 Hz over 2.5 s. By day only, not on oncoming
vehicles. Labelled real cases: 16 of 25 blinking read, 50 of 52 quiet. A model trained on TLD-LOKI
(public turn-signal dataset) was tried and dropped: its 2.5 fps frames are too slow to see a 1.5 Hz
blink and it read 7 of 25.

### People — pose, facing, child, crossing intent

- **Pose:** Apple Vision's body-pose request on person crops (`PoseReader`, about 12–15 ms per read on
  the Mac). `FacingEstimator` turns the keypoints into the direction a person faces: shoulder width against
  torso height says how square-on they are, and which side's joints are seen more surely (plus the
  nose) says left or right.
- **Child:** `ChildEstimator` marks a child when two of three cues agree: body proportions, a taller
  person beside them, and height against the people around (height from the
  ground-contact distance). Children make the pedestrian rule look further and warn earlier.
- **Crossing intent:** a logistic regression on what the tracker already measures (distance,
  sideways offset, sideways speed towards our path, closing speed, our speed), trained on PIE's
  annotations only (no video needed; boxes turned into metres with PIE's camera calibration). Target:
  starts crossing in front of the car within 2 s. PIE test AUC 0.77 (sideways speed alone 0.72),
  AP 0.20 at a 5.5 % base rate. Logged per person (`int` in `tracks.jsonl`) but not used by any rule
  yet: our own speed weighs so much that a person walking briskly onto a zebra 20 m ahead at
  29 km/h scores only 0.31. Build: `ida-intent build | train` (`intent.py`).

### Anonymisation — faces and plates

`ida-anonymize` blurs faces (Vision, on the whole frame and 6 overlapping tiles, because small faces
are missed on a whole 1080p frame), the head area of every detected person, and number plates
(YOLO11 plate detector, same tiles), with a margin and a short temporal hold. On a 200-frame check
faces passed and 4 of 130 vehicle frames had a missed plate. See [Privacy](07-privacy-and-anonymization.md).

## 5.4 Datasets

All downloads live under `data/datasets/` (git-ignored). Licences are recorded per script.

| Dataset | Used for | Licence |
|---|---|---|
| COCO (via Ultralytics weights) | object detector | CC BY 4.0 data, AGPL-3.0 weights |
| BDD100K | sign boxes, light-state crops, marking extractor test | UC Berkeley, non-commercial |
| Mapillary Traffic Sign Dataset (MTSD) | sign detector, sign crops | CC BY-NC-SA |
| GTSRB | sign crops | research use |
| ATLAS (FZI Karlsruhe) | light state and arrows | CC BY-NC-SA 4.0 |
| PIE (annotations only) | crossing intent | MIT |
| Open Images (715-photo sample) | animal recall check | CC BY 4.0 |
| TLD-LOKI | turn-signal model (tried, dropped) | non-commercial |
| Own drives (5 drives, 2.5 h, 10–15 Dec 2026) | brake lamps, every rule's tuning and evaluation | own; raw video never leaves the Mac |

## 5.5 Training

- **Detectors:** Ultralytics on `mps`.
- **Crop classifiers** (`classifier.py`, shared by lights, arrows, signs and brake lamps): three
  blocks of two 3×3 conv + BatchNorm + ReLU layers (32, 64, 128 channels), max-pooling between them,
  global average pooling, dropout 0.2, linear head. AdamW, one-cycle learning rate (max 3e-3),
  batch 256, 20–25 epochs, class-balanced loss (yellow lights and rare signs are scarce), horizontal
  flips only where the class doesn't depend on left/right (arrow classes swap when flipped).
  Exported with `coremltools` as an image classifier, so Vision runs it directly.
- **Splits by drive or recording, never by frame:** frames of one drive are near-duplicates. ATLAS
  and PIE use their own drive-level splits; the brake-lamp set holds out every fourth minute.
- **Check after export:** every `report` command runs the exported Core ML model (macOS runs Core
  ML too) on the test split, so what is measured is what the phone runs.

## 5.6 Evaluating the whole system

Perception metrics say little about whether alerts are right, so the main yardstick is the alerts
themselves, scored on labelled drives with the exact pipeline the phone runs (`DrivePipeline`).

```mermaid
flowchart LR
    R[Raw session<br/>video + sensors] --> DT[ida-replay detect --road<br/>models on every frame]
    DT --> RK[ida-replay risk<br/>tracks + alerts]
    RK --> LB[ida-label build / serve / write<br/>clips, local answering page]
    LB --> LJ[labels.json]
    LJ --> EV[ida-replay eval --replayed<br/>pass table, margins, false alerts / 30 min]
    DT --> EV
```

- **Synthetic scenarios.** `ida-replay demo --scenario all` builds 14 drives (stopped traffic, lead
  braking, cut-in, pedestrian, child, cyclist, animal, red light, arrow lights, town, lane drift,
  …) with `labels.json`: which alert must fire, how early, and which must not. They pass at every
  heat level.
- **Real drives.** `ida-label` cuts a short clip around each alert the app gave and around moments
  where it might have missed something (people walking towards our path, vehicles drifting into our
  lane, blinking cars), and serves a keyboard-driven answering page on `127.0.0.1` (raw video stays
  local). Answers become `labels.json`: real alert, false alarm, or "should have warned by time t".
- **Metrics** (`ida-replay eval`): share of should-warn labels warned early enough, warning margin
  (warnings more than 10 s after the event are not counted as a time), false alerts per 30 minutes
  of normal driving, per-kind tables (real alerts kept / false alarms still given), turn signals
  read / quiet.
- **Report** (`ida-replay report`, M6): the same evaluation three times — every frame, at the phone's
  rates when cool, and when hot — split by conditions (day/night from the camera's exposure, speed
  band from GPS, and `tags` such as `rain` added with `ida-label tag`), by alert kind, and with
  per-class detection and tracking statistics (detections per frame, median confidence, track life,
  share of tracks under 0.5 s). There are no hand-drawn boxes, so these are stability figures, not
  precision and recall. Each report is saved as `report.md` and `report.json` in
  `data/reports/<date>_<model set>`, where the model set is a hash of every model's weights, and is
  compared with the one before. `ida-replay detect` records which models made its output
  (`models.json`), and the report lists drives whose detections came from other models.

State on 16 Dec 2026 (five drives, 2.5 h, replayed with the models):

| | Result |
|---|---|
| Should-warn labels warned early enough | 80 of 95 (incl. synthetic) |
| False alerts in normal driving | 23 in 16.4 min (target < 1 per 30 min; M6) |
| Real alerts kept / false still given, by kind | crossing 40/45 · 4/39; STOP 11/11 · 4/27; red light 6/6 · 2/10; cut-in 6/12 · 3/43; pedestrian 5/6 · 2/20 |
| Turn signals | 16 of 25 read, 50 of 52 quiet |

Every rule change is checked on all drives, at nominal and `--heat serious`, and against the
synthetic scenarios before it is kept.

## 5.7 Lessons learned

- **Calibrate the camera geometry against the data, not the spec sheet.** PIE's camera pitch is
  stored as −10°, which means *up*; reading it as down put pedestrians 2–3 m away. A sanity check
  on the distance distribution caught it.
- **Check what the confidence number means** (Vision's renormalised label confidence, above).
- **Public data from another country isn't enough.** US traffic lights alone failed on European reds;
  German signs and lights carried over to Portugal well.
- **Frame rate matters for temporal cues.** A 1.5 Hz blink needs more than a 2.5 fps dataset.
- **Self-labelling from motion works** for brake lamps, when the label rule only keeps the clear
  cases.
- **A learned score isn't automatically better than the rule it would gate.** The crossing-intent
  model ranks well on PIE but would have silenced real warnings on our drives, so it is logged only
  until real labelled cases say otherwise.
