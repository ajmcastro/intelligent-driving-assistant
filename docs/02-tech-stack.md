# 2. Tech stack

## 2.1 Summary

| Layer | Technology | Why |
|---|---|---|
| Language (apps) | **Swift 6** with strict concurrency | Native performance and direct access to camera, Neural Engine and sensors |
| UI | **SwiftUI**, 2D overlays with `Canvas` (Metal only if profiling shows a need) | Modern, declarative, same code for iPhone and iPad |
| 3D | **RealityKit** (`RealityView`) for the 3D scene view and AR overlays; **MapKit** 3D map; USDZ models | Apple's current 3D engine, runs well alongside camera and Core ML. See [UI, UX and 3D](09-ui-ux.md) |
| Project structure | Thin Xcode app target + local **Swift Package** (`DriveKit`) holding all logic | Logic builds and tests with `swift build` / `swift test`, runs on iOS and macOS |
| Camera | **AVFoundation** (`AVCaptureSession`, `AVCaptureMultiCamSession` for wide + ultra-wide) | Full control of format, frame rate, focus, exposure, stabilisation |
| Video encoding | **AVAssetWriter** (HEVC) for recording; **VideoToolbox** for the iPad stream | Hardware encoders, low power |
| On-device ML | **Core ML** (Neural Engine) + **Vision** framework | Fastest and coolest way to run models on iPhone |
| Built-in Vision models | Human body pose, face detection, text recognition | No training needed |
| Location / motion | **Core Location** (`CLLocationUpdate.liveUpdates(.automotiveNavigation)`), **Core Motion** (`CMMotionManager` device motion at 100 Hz) | Speed, heading, position, acceleration, gravity (for camera tilt) |
| Audio alerts | **AVSpeechSynthesizer** + short system tones | Spoken pt-PT alerts |
| iPhone → iPad | **Network.framework** with Bonjour and peer-to-peer Wi-Fi | Works in the car without router or internet |
| OBD (Part 2) | **ExternalAccessory** framework (OBDLink MX+ is an Apple-certified Bluetooth accessory) | Only supported route for this adapter on iOS |
| Tests | **Swift Testing** (`@Test`) + replay-based integration tests | Deterministic tests on recorded drives |
| ML language | **Python 3.12**, managed with **uv** | Your strongest environment |
| Training | **PyTorch** on Apple GPU (MPS), **Ultralytics** for detectors | Runs well on M4 Max / 64 GB |
| Conversion | **coremltools** (FP16, optional 8-bit palettisation) | PyTorch → Core ML `.mlpackage` |
| Labelling | **CVAT** or **Label Studio** (local, Docker) with model pre-labels | Fast correction of auto-labels |
| Experiment tracking | **MLflow** (local) or plain YAML + CSV | Keep it light; your choice |
| Mac tools | Swift command-line tools in `DriveKit` (`ida-replay`, `ida-anonymize`) | Reuse the exact app pipeline on the Mac |

## 2.2 Models (first choices)

Details in [ML pipeline](05-ml-pipeline.md).

| Task | First choice | Alternative | Licence (fine for personal use) |
|---|---|---|---|
| Object detection | YOLO11 s/m (Ultralytics), fine-tuned | RT-DETR / D-FINE | AGPL-3.0 / Apache-2.0 |
| Traffic signs | Same detector family trained on sign classes + small classifier on crops | — | depends on data |
| Traffic light state | Classifier on light crops | — | — |
| Lanes / markings | YOLO segmentation for markings, or UFLDv2 for lane lines | Road segmentation model | AGPL / MIT |
| Depth | Depth Anything V2 Small (Apple publishes a Core ML version) | Depth Pro (heavier) | Apache-2.0 |
| Pedestrian pose | Apple Vision `VNDetectHumanBodyPoseRequest` | — | built-in |
| Faces (blurring) | Apple Vision face detection | — | built-in |
| Number plates (blurring) | Pretrained open YOLO plate detector, fine-tuned on Portuguese plates | — | varies |

### As built (Dec 2026)

The first choices above held, with these differences (details in [Models](05-ml-pipeline.md)):

| Planned | Built |
|---|---|
| Fine-tuned YOLO for all road users | COCO YOLO11s as is; effort went into geometry and rules |
| YOLO-seg or UFLDv2 for lanes | TwinLiteNet (MIT, 0.4 M params) on the bottom of the frame, plus a hand-built zebra/stop-line finder |
| Sign classes in the detector | One-class sign detector (YOLO11s, 1280 px) + 48 px crop classifier |
| Depth Anything V2 | Deferred: ground + size distance fusion was enough so far |
| CVAT / Label Studio, MLflow | Not needed: `ida-label` (own clip-and-answer page) for alert labels; brake lamps self-labelled from motion; plain JSON reports |
| Temporal model for turn signals | Amber-share blink detector (no model); a TLD-LOKI model was tried and dropped |
| Crossing intent model | Logistic regression on track features (PIE annotations), logged only |

## 2.3 Why not other options

| Option | Reason not chosen |
|---|---|
| Flutter / React Native | Camera and Neural Engine access would still need native Swift; adds a layer without benefit |
| Python on the iPhone | Not practical for real-time camera + Neural Engine |
| ARKit | Loses tracking in a moving car and takes over the camera |
| LiDAR for distance | ~5 m range, blocked by the windshield |
| CarPlay display | Fixed templates only; no live video |
| TensorFlow Lite / ONNX Runtime on iOS | Work, but Core ML gets the best Neural Engine use and lowest heat |

## 2.4 Tooling versions

Use the latest stable Xcode and iOS SDK available when M0 starts; set the minimum iOS version to the
version running on the iPhone 18 Pro Max and the iPad Pro (both will be on the current iOS). Exact
versions are pinned in the repo (`.xcode-version`, `ml/pyproject.toml`, `uv.lock`) during M0.

## 2.5 Apple Developer account

The owner has a **paid Apple Developer Program** account. Builds installed from Xcode last a year,
and TestFlight can be used for easy installs on the iPhone and iPad.

The signing team is selected in Xcode (Settings → Accounts, then the target's Signing & Capabilities)
and kept out of shared files where possible; the Apple ID itself is never written into the repo.
