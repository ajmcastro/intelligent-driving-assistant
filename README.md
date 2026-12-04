# IDA — Intelligent Driving Assistant

An iPhone mounted on the windshield records the road with synchronised GPS, motion and heading, and
(from milestone M1) detects road users, signs and markings to give timely alerts. An iPad becomes a
second display in M5; an OBDLink MX+ adds car data in Part 2. Personal project, Portugal, Mazda CX-5
first.

Plan and design: [docs/](docs/README.md). Current state: **M0 — foundations and drive recorder**.

## What M0 gives you

- **iOS app** (iPhone + iPad): 3D car home screen, drive recorder (1080p30 HEVC + sensors), session
  list with replay (video, HUD, map, brake markers), mount calibration, device report.
- **`DriveKit`** Swift package with all logic, tested on the Mac.
- **`ida-replay`** (macOS): inspect sessions, check sync, generate a synthetic demo drive.
- **`ida-anonymize`** (macOS): blur faces and number plates before any session is reused.
- **`ml/`** (Python): read sessions into pandas, export the plate detector to Core ML.

## Quick start

Requirements: Xcode 27+, `uv`, a paid Apple Developer account for running on devices.

```bash
cd Packages/DriveKit && swift test
```

```bash
cd Packages/DriveKit && swift run ida-replay demo --out ../../data/sessions
```

```bash
cd ml && uv sync && uv run pytest -q
```

Open `App/IDA.xcodeproj` in Xcode and run the `IDA` scheme on a Simulator. The Simulator has no
camera: open Sessions and tap the wand to generate a demo drive.

### Running on your iPhone / iPad

1. Copy `App/Config/Signing.local.xcconfig.example` to `App/Config/Signing.local.xcconfig` and set
   your Team ID and a bundle prefix (this file is git-ignored).
2. Connect the device, trust the Mac, enable Settings → Privacy & Security → Developer Mode.
3. Run the `IDA` scheme on the device.

Recorded sessions appear in Files → On My iPhone → IDA → Sessions, and in Finder when the phone is
connected. Copy them to `data/sessions/` and anonymise them before any other use:

```bash
cd Packages/DriveKit && swift run -c release ida-anonymize ../../data/sessions/<session> --out ../../data/anonymized
```

## Layout

```
App/            Xcode project (thin SwiftUI app)
Packages/       DriveKit Swift package (DriveCore, Capture, Recording, Replay, Anonymizer, DriveUI, Scene3D, CLIs)
ml/             Python tooling (uv)
docs/           analysis, architecture, roadmap, UI/UX, privacy
data/           sessions and datasets (git-ignored)
models/         exported Core ML models (git-ignored, see models/README.md)
```
