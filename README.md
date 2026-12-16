<div align="center">

<img src="docs/images/ida-icon.png" width="96" alt="IDA app icon">

# IDA — Intelligent Driving Assistant

**An iPhone on the windshield that watches the road and warns before trouble.**

On-device perception, tracking and risk rules for Portuguese roads, built in Swift and Core ML,
with models trained on a laptop and every alert evaluated on real, labelled drives.

![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![iOS 27](https://img.shields.io/badge/iOS-27-000000?logo=apple&logoColor=white)
![Core ML](https://img.shields.io/badge/Core%20ML-Neural%20Engine-34C759)
![Python 3.12](https://img.shields.io/badge/Python-3.12-3776AB?logo=python&logoColor=white)
![PyTorch MPS](https://img.shields.io/badge/PyTorch-MPS-EE4C2C?logo=pytorch&logoColor=white)
![Status](https://img.shields.io/badge/status-M4%20done%20·%20M5%20next-2EA6A0)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

<img src="docs/images/scene-3d.png" width="820" alt="IDA's 3D scene: a person crossing at a zebra, a car cutting in, a child beside a parent and a dog, with predicted paths and the ego corridor">

<sub>The 3D chase view (RealityKit), rendered offscreen from a test scene: a person stepping onto a
zebra crossing (warning), a car cutting in, a child beside a parent, a dog trotting in from the
verge, with their predicted paths and our corridor.</sub>

</div>

> [!IMPORTANT]
> IDA is **advisory only**. It never controls the car, is a personal research project, and is not
> a certified driver-assistance system. Keep your eyes on the road.

## What it does

| | |
|---|---|
| 🎥 **Records** | 1080p HEVC video with GPS, 100 Hz motion and compass on one clock; replayable anywhere |
| 🚗 **Sees** | Vehicles, people, cyclists, animals, traffic lights (colour and arrow), Portuguese signs, lane lines, zebra crossings and stop lines |
| 📏 **Measures** | Distance, closing speed and time to collision for every tracked object, from camera geometry alone |
| 🧠 **Anticipates** | Cars cutting in, the car ahead braking (brake lamps), turn signals, people about to cross, children |
| 🔔 **Warns** | 14 alert types with Portuguese voice: collision, brake, headway, lead braking, cut-in, pedestrian, cyclist (1.5 m), animal, speeding, red light, STOP, crossing, lane departure |
| 🕶️ **Shows** | Live AR overlay on the video, a 3D chase view, a 3D map, and a HUD built for a glance |
| 🔒 **Protects privacy** | Faces and number plates blurred before any recording is reused; raw video never leaves the owner's devices |

## How it works

```mermaid
flowchart LR
    A[📷 Camera<br/>+ GPS, motion] --> B[Perception<br/>7 Core ML models<br/>+ Vision pose]
    B --> C[Tracking<br/>ByteTrack + Kalman]
    C --> D[World model<br/>distance · speed · TTC<br/>lanes · intent]
    B --> E[Road state<br/>limit · light · STOP]
    D --> F[Risk rules]
    E --> F
    F --> G[Alert engine<br/>persistence · cooldown]
    G --> H[🔊 Voice + tones<br/>AR · 3D · HUD]
```

The same `DrivePipeline` runs live on the phone and on the Mac over recorded drives, so a drive can
be replayed, scored against labels and tuned without leaving the desk.

| Model | Job | Trained on |
|---|---|---|
| YOLO11s | Road users, traffic lights | COCO |
| TwinLiteNet | Lane lines, drivable area | BDD100K |
| YOLO11s (1 class) + small CNN | Traffic signs → 30 Portuguese types | Mapillary signs, GTSRB, rendered Portuguese signs |
| Small CNNs | Light colour, light arrow | BDD100K, ATLAS |
| Small CNN | Brake lamps of the car ahead | Own drives, labelled automatically from motion |
| Logistic regression | Pedestrian crossing intent | PIE annotations |
| YOLO11 + Vision | Number plates, faces (blurring) | Pretrained |

Distance, turn signals, zebra crossings, children and the mount angle are geometry and signal
processing on top of these, so they can be tested exactly. Full details:
**[Models, training and evaluation](docs/05-ml-pipeline.md)** · **[Architecture](docs/03-architecture.md)**.

## Results so far

Five real drives (2.5 h, town and motorway, two cars), every alert reviewed by hand, plus 14
synthetic scenarios:

| | |
|---|---|
| Synthetic scenarios | 14 / 14 pass, also with the phone hot |
| Real alerts kept | crossing 40/45 · STOP 11/11 · red light 6/6 · pedestrian 5/6 |
| Should-warn labels warned in time | 80 / 95 |
| False alerts in normal driving | still too many (23 in 16 min): the main goal of the next rounds |
| Live vs replay agreement | 96.6 % of detections |

## Roadmap

| | Milestone | |
|---|---|---|
| ✅ | **M0** Drive recorder, replay, blurring | |
| ✅ | **M1** Live view, HUD, object detection | |
| ✅ | **M2** Tracking, distance, collision warnings, 3D view | |
| ✅ | **M3** Signs, traffic lights, lanes, zebra crossings | |
| ✅ | **M4** Pedestrians, children, animals, cut-ins, brake lamps, turn signals | gaps listed |
| ⏳ | **M5** iPad as a second display, alert design | next |
| ⬜ | **M6** Heat, battery, false-alert tuning, evaluation set | |
| ⬜ | **M7–M8** Car data over OBD-II (OBDLink MX+) | |

Each milestone's tasks, results and open points: [docs/04-roadmap.md](docs/04-roadmap.md).

## Quick start

Requirements: a Mac with Apple silicon, Xcode 27+, [`uv`](https://docs.astral.sh/uv/). Running on an
iPhone needs a paid Apple Developer account.

**Run the tests and a synthetic drive (no phone needed)**

```bash
cd Packages/DriveKit && swift test
```

```bash
cd Packages/DriveKit && swift run ida-replay demo --scenario all --out ../../data/sessions
```

```bash
cd Packages/DriveKit && swift run ida-replay eval ../../data/sessions
```

**Python side**

```bash
cd ml && uv sync && uv run pytest -q
```

**The app.** Open `App/IDA.xcodeproj` and run the `IDA` scheme on an iPhone Simulator. The Simulator
has no camera: use Sessions → Demo drive and choose Detections → Recorded to see tracking, alerts and
the 3D view.

**Models.** Model files are not in the repository (licences and size). Each is rebuilt by one command
listed in [models/README.md](models/README.md); without the object detector the app shows
"No detector".

<details>
<summary><b>Running on an iPhone</b></summary>

1. Copy `App/Config/Signing.local.xcconfig.example` to `App/Config/Signing.local.xcconfig` and set
   your Team ID and a bundle prefix (the file is git-ignored).
2. Connect the phone, trust the Mac, enable Settings → Privacy & Security → Developer Mode.
3. Run the `IDA` scheme on the device. Mount the phone in landscape, top edge to the left.

Recorded drives appear in Files → On My iPhone → IDA → Sessions. Copy them to `data/sessions/`, then
replay, score and anonymise them on the Mac:

```bash
cd Packages/DriveKit && swift run ida-replay detect ../../data/sessions/<session> --road --no-video
```

```bash
cd Packages/DriveKit && swift run -c release ida-anonymize ../../data/sessions/<session> --out ../../data/anonymized
```

All commands are listed in [CLAUDE.md](CLAUDE.md#commands).
</details>

## Repository

```
App/                 thin SwiftUI app (iPhone + iPad)
Packages/DriveKit/   all logic as a Swift package, tested on the Mac
  DriveCore · Capture · Recording · Replay · Perception · Tracking · WorldModel
  Risk · Anonymizer · DriveUI · Scene3D · ida-replay · ida-anonymize
ml/                  Python: session reader, training, Core ML export, labelling tool
docs/                analysis, architecture, models, roadmap, privacy, UI/UX
models/, data/       git-ignored: exported models, drives, datasets
```

## Documentation

| | |
|---|---|
| [Analysis](docs/01-analysis.md) | What is feasible with one phone, constraints, Portugal specifics |
| [Tech stack](docs/02-tech-stack.md) | Technologies and why, planned vs built |
| [Architecture](docs/03-architecture.md) | Data flow, session format, camera geometry, tracking, world model, rules and alerts |
| [Models, training and evaluation](docs/05-ml-pipeline.md) | Every model: architecture, data, training, metrics; evaluating alerts on real drives |
| [Roadmap](docs/04-roadmap.md) | Milestones, results and every experiment as it happened |
| [Privacy](docs/07-privacy-and-anonymization.md) | Blurring and data handling |
| [Developer guide](docs/08-developer-guide.md) | Swift and iOS for a Python / ML engineer |
| [UI, UX and 3D](docs/09-ui-ux.md) | Design language, AR view, 3D scene, alerts |
| [OBD integration](docs/06-obd-integration.md) | Car data plan (Part 2) |

## Licences and credits

The code in this repository is released under the [MIT License](LICENSE). The TwinLiteNet model
definition in `ml/src/ida_ml/third_party/` is MIT too, with its own copyright notice.

That licence covers the code only. The models and datasets it downloads keep their own terms, and
several are **non-commercial**:

| Used for | Licence |
|---|---|
| YOLO11 weights and the Ultralytics library (training scripts only) | AGPL-3.0 |
| BDD100K (UC Berkeley) | non-commercial |
| Mapillary Traffic Sign Dataset | CC BY-NC-SA |
| ATLAS traffic lights (FZI) | CC BY-NC-SA 4.0 |
| GTSRB | research use |
| TwinLiteNet weights, PIE annotations | MIT |

None of these weights or datasets are in this repository. Anyone who ships a product built with them
takes on their terms (AGPL means publishing the source of the whole product). Check each licence
before any use beyond personal research.
