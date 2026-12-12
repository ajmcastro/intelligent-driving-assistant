# Intelligent Driving Assistant (IDA) — Project Docs

IDA turns an iPhone mounted on the windshield into an advisory driving assistant. It uses the camera
and the phone's sensors to detect road users, signs and road markings, predict dangerous situations,
and show live annotated video, alerts, speed, heading and location. A later part adds data from the
car itself through an OBDLink MX+ OBD-II adapter.

**IDA is advisory only.** It never controls the car, and it is designed to need no touch while the
car is moving.

## Documents

| # | Document | What it covers |
|---|---|---|
| 1 | [Analysis](01-analysis.md) | Requirements, what is feasible, constraints, risks, Portugal-specific points |
| 2 | [Tech stack](02-tech-stack.md) | Chosen technologies and why |
| 3 | [Architecture](03-architecture.md) | Modules, data flow, recording format, replay, geometry, risk engine |
| 4 | [Roadmap](04-roadmap.md) | Milestones M0–M8 with tasks and "done when" criteria |
| 5 | [ML pipeline](05-ml-pipeline.md) | Models, classes, datasets, training on the Mac, Core ML export, evaluation |
| 6 | [OBD integration](06-obd-integration.md) | OBDLink MX+, PIDs, per-car profiles (Mazda CX-5, CX-60, MX-5, Škoda Kodiaq, Mitsubishi Pajero) |
| 7 | [Privacy and anonymization](07-privacy-and-anonymization.md) | Face and number-plate blurring, data handling |
| 8 | [Developer guide](08-developer-guide.md) | Xcode and Swift orientation for a Python/ML engineer, devices, simulator |
| 9 | [UI, UX and 3D](09-ui-ux.md) | Design principles, AR view, 3D scene view, map, layouts, alerts, visual language |

## Decisions so far

| Topic | Decision |
|---|---|
| Use | Personal use only, not App Store. Non-commercial dataset and model licences (e.g. AGPL, CC-BY-NC) are acceptable. |
| Country | Portugal: right-hand traffic, Portuguese road signs (Regulamento de Sinalização do Trânsito, Vienna Convention style). |
| Sensing device | iPhone 18 Pro Max on the windshield. |
| Display | iPhone only until M5; iPad Pro 11" (M5) added in M5. iOS Simulator (iPhone and iPad) used during development. |
| Developer | Senior ML engineer, strong Python, new to Swift/iOS. Docs and code explain Swift/iOS concepts as they appear. |
| Dev machine | MacBook with M4 Max, 64 GB RAM. All training is local (PyTorch on the Mac GPU); no cloud GPU for now. |
| Cars | Mazda CX-5 (2026, new generation) first; later Mazda CX-60 (10/2025), MX-5 ND (2016), Škoda Kodiaq (2025) and Mitsubishi Pajero (1998, 2.8 TD GLS, long wheelbase). |
| Privacy | Automatic blurring of faces and number plates on recorded data. |
| UI / UX | Best possible look and usability; 3D where it helps (AR overlays on video, 3D "digital twin" scene, 3D map). See [UI, UX and 3D](09-ui-ux.md). |
| Apple Developer | Paid Apple Developer Program account (signing team set in Xcode, not stored in the repo). |
| Execution | Milestones start only when the owner says so (e.g. "Start M0"). |

## Open questions to settle later

- Alert language: Portuguese (pt-PT), English, or both. Default proposal: pt-PT voice alerts, English UI during development.
- Exact windshield mount and power setup (affects heat; see [Analysis](01-analysis.md#4-heat)).
- iPhone 18 Pro Max camera formats and sensors: checked on the device during M0.
