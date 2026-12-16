// swift-tools-version: 6.2
// DriveKit holds all IDA logic so it can be built and tested with `swift build` / `swift test`
// and reused by the iOS app and by the macOS command-line tools.

import PackageDescription

let package = Package(
    name: "DriveKit",
    platforms: [
        .iOS("27.0"),
        .macOS("27.0"),
    ],
    products: [
        .library(name: "DriveCore", targets: ["DriveCore"]),
        .library(name: "Capture", targets: ["Capture"]),
        .library(name: "Recording", targets: ["Recording"]),
        .library(name: "Replay", targets: ["Replay"]),
        .library(name: "Anonymizer", targets: ["Anonymizer"]),
        .library(name: "Perception", targets: ["Perception"]),
        .library(name: "Tracking", targets: ["Tracking"]),
        .library(name: "WorldModel", targets: ["WorldModel"]),
        .library(name: "Risk", targets: ["Risk"]),
        .library(name: "DriveUI", targets: ["DriveUI"]),
        .library(name: "Scene3D", targets: ["Scene3D"]),
        .library(name: "Link", targets: ["Link"]),
        .executable(name: "ida-replay", targets: ["ida-replay"]),
        .executable(name: "ida-anonymize", targets: ["ida-anonymize"]),
    ],
    targets: [
        // Shared types, session format, geometry. No platform-specific frameworks.
        .target(name: "DriveCore"),
        // Live sensors: camera, location, motion, heading, device state (iOS).
        .target(name: "Capture", dependencies: ["DriveCore"]),
        // Writes a drive session to disk (video + JSON Lines sensor logs).
        .target(name: "Recording", dependencies: ["DriveCore"]),
        // Reads a session back and replays it as time-ordered events; also builds demo sessions.
        .target(name: "Replay", dependencies: ["DriveCore", "Recording"]),
        // Face and number-plate blurring.
        .target(name: "Anonymizer", dependencies: ["DriveCore", "Replay"]),
        // Object detection (Core ML via Vision), latest-frame-only pipeline, performance figures.
        .target(name: "Perception", dependencies: ["DriveCore"]),
        // Multi-object tracker (ByteTrack-style, Kalman per box): stable IDs over frames.
        .target(name: "Tracking", dependencies: ["DriveCore"]),
        // Tracks → objects in car coordinates: fused distance, closing speed, TTC, ego path.
        .target(name: "WorldModel", dependencies: ["DriveCore", "Tracking"]),
        // Hazard rules (forward collision, following distance, ...), alert engine, full pipeline.
        .target(name: "Risk", dependencies: ["DriveCore", "Tracking", "WorldModel", "Replay"]),
        // Design system and reusable SwiftUI views.
        .target(name: "DriveUI", dependencies: ["DriveCore"]),
        // RealityKit 3D content.
        .target(name: "Scene3D", dependencies: ["DriveCore", "DriveUI"]),
        // iPhone → iPad link (M5): Bonjour discovery, framed messages over TCP, reconnects.
        .target(name: "Link", dependencies: ["DriveCore", "DriveUI"]),

        .executableTarget(name: "ida-replay", dependencies: ["DriveCore", "Replay", "Recording", "Perception",
                                                          "Tracking", "WorldModel", "Risk"]),
        .executableTarget(name: "ida-anonymize", dependencies: ["DriveCore", "Replay", "Anonymizer"]),

        .testTarget(name: "DriveCoreTests", dependencies: ["DriveCore"]),
        .testTarget(name: "ReplayTests", dependencies: ["DriveCore", "Recording", "Replay"]),
        .testTarget(name: "AnonymizerTests", dependencies: ["DriveCore", "Anonymizer"]),
        .testTarget(name: "PerceptionTests", dependencies: ["DriveCore", "Perception"]),
        .testTarget(name: "TrackingTests", dependencies: ["DriveCore", "Tracking"]),
        .testTarget(name: "RiskTests", dependencies: ["DriveCore", "Tracking", "WorldModel", "Risk", "Replay"]),
        .testTarget(name: "Scene3DTests", dependencies: ["DriveCore", "DriveUI", "Scene3D"]),
        .testTarget(name: "LinkTests", dependencies: ["DriveCore", "DriveUI", "Link"]),
    ],
    swiftLanguageModes: [.v6]
)
