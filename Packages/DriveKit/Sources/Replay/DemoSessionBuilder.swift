import CoreGraphics
import CoreMedia
import CoreVideo
import DriveCore
import Foundation
import Recording

/// Generates a synthetic drive (video + sensors) in the normal session format.
///
/// Used where no real recording exists: the iOS Simulator (no camera), tests, and tool demos.
/// The scene is rendered with the same camera geometry as `Geometry`, so distances measured on
/// the synthetic video are exact and can be used to test geometry code.
///
/// Default scenario: 50 km/h on a two-lane road in Lisbon, following a car that drives slightly
/// slower; at `brakeStart` the ego car brakes firmly for 2 s, then continues more slowly.
/// `scenario(_:)` gives others (stopped traffic, lead car braking hard, steady following) with
/// `labels.json` saying which alerts should fire.
///
/// Because the detector doesn't recognise the drawn car, the builder also writes
/// `detections.jsonl` with the lead car's exact box (plus a little noise and missed frames, at
/// ~20 fps), so tracking, distance and alerts can be tested in the Simulator and on the Mac.
public struct DemoSessionBuilder: Sendable {
    public enum Scenario: String, Sendable, CaseIterable {
        /// Following a slightly slower car; the driver brakes once. No alert expected.
        case following
        /// Approaching stopped traffic at 50 km/h; the driver brakes late. Forward warning expected.
        case stoppedTraffic = "stopped-traffic"
        /// Following at ~1.4 s; the lead car brakes hard to a stop. Warning expected.
        case leadBraking = "lead-braking"
        /// Steady following at 2 s with mild speed changes. No alert expected.
        case steady
    }

    public var duration: Double = 20
    public var fps: Double = 30
    public var width = 1280
    public var height = 720
    public var horizontalFOV = 68.0
    public var pitch = 0.03
    public var car: CarProfile = .cx5
    public var egoSpeed = 13.9  // m/s
    public var leadSpeed = 12.5
    public var leadStartDistance = 35.0
    public var brakeStart = 12.0
    public var brakeDuration = 2.0
    public var brakeDecel = 3.4  // m/s²
    /// Lead car braking (nil = never), m/s², to a stop at most.
    public var leadBrakeStart: Double?
    public var leadBrakeDuration = 10.0
    public var leadBrakeDecel = 0.0
    public var start = (lat: 38.7436, lon: -9.1602)
    public var course = 20.0  // degrees from north
    /// Write ground-truth detections of the lead car (see type comment).
    public var writesDetections = true
    public var scenarioName = Scenario.following.rawValue

    public init() {}

    /// A preset scenario.
    public static func scenario(_ s: Scenario) -> DemoSessionBuilder {
        var b = DemoSessionBuilder()
        b.scenarioName = s.rawValue
        switch s {
        case .following:
            break
        case .stoppedTraffic:
            b.duration = 12
            b.leadSpeed = 0
            b.leadStartDistance = 90
            b.brakeStart = 4.6
            b.brakeDuration = 10
            b.brakeDecel = 6
        case .leadBraking:
            b.duration = 14
            b.leadSpeed = b.egoSpeed
            b.leadStartDistance = 21
            b.leadBrakeStart = 6
            b.leadBrakeDecel = 6
            b.brakeStart = 7.4
            b.brakeDuration = 10
            b.brakeDecel = 7.5
        case .steady:
            b.duration = 20
            b.leadSpeed = b.egoSpeed
            b.leadStartDistance = 30
            b.leadBrakeStart = 8
            b.leadBrakeDuration = 2
            b.leadBrakeDecel = 1.0
            b.brakeStart = 8.3
            b.brakeDuration = 2
            b.brakeDecel = 1.0
        }
        return b
    }

    /// What should happen, for `labels.json`.
    public var labels: SessionLabels {
        if let collision = noReactionCollisionTime() {
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["fcw", "brake", "lead_braking"], eventTime: collision, lead: 1.5,
                      note: "Collision \(String(format: "%.1f", collision)) s into the video if the driver did not brake."),
            ])
        }
        return SessionLabels(scenario: scenarioName, expectations: [
            .init(shouldWarn: false, kinds: ["fcw", "brake"], note: "Normal driving: no forward warning."),
        ])
    }

    /// When the front bumper would reach the lead car if the ego car kept its initial speed
    /// (seconds from the start), or nil if it never would within the session.
    public func noReactionCollisionTime() -> Double? {
        let lead = leadMotion
        var t = 0.0
        while t < duration {
            let gap = leadStartDistance + lead.state(at: t).x - egoSpeed * t - car.cameraBehindBumper
            if gap <= 0 { return t }
            t += 0.01
        }
        return nil
    }

    public var intrinsics: CameraIntrinsics {
        CameraIntrinsics.fromHorizontalFOV(degrees: horizontalFOV, width: width, height: height)
    }

    // MARK: - Kinematics (closed form so every stream agrees)

    var egoMotion: Motion1D {
        Motion1D(v0: egoSpeed, phases: [(brakeStart, brakeStart + brakeDuration, -brakeDecel)])
    }

    var leadMotion: Motion1D {
        Motion1D(v0: leadSpeed, phases: leadBrakeStart.map { [($0, $0 + leadBrakeDuration, -leadBrakeDecel)] } ?? [])
    }

    func egoAcceleration(_ t: Double) -> Double { egoMotion.state(at: t).a }
    func egoVelocity(_ t: Double) -> Double { egoMotion.state(at: t).v }
    func egoDistance(_ t: Double) -> Double { egoMotion.state(at: t).x }

    /// Distance from the camera to the rear of the lead car at time t.
    public func leadDistance(_ t: Double) -> Double {
        leadStartDistance + leadMotion.state(at: t).x - egoDistance(t)
    }

    /// The lead car's box in the image at time t (normalised), or nil when too close or off-image.
    public func leadBox(_ t: Double, intrinsics k: CameraIntrinsics) -> Detection? {
        let d = leadDistance(t)
        let cam = car.cameraHeight
        guard d > 2.5, let bl = project(x: -0.9, y: cam, z: d, k: k), let tr = project(x: 0.9, y: cam - 1.5, z: d, k: k)
        else { return nil }
        let W = Double(width), H = Double(height)
        let x0 = max(0, bl.x / W), x1 = min(1, tr.x / W), y0 = max(0, tr.y / H), y1 = min(1, bl.y / H)
        guard x1 > x0, y1 > y0 else { return nil }
        return Detection(cls: .car, p: 0.9, x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }

    // MARK: - Build

    /// Writes the session into a new folder inside `root` and returns its URL.
    @discardableResult
    public func build(in root: URL) async throws -> URL {
        let k = intrinsics
        let clock = ClockReference.current()
        let t0 = HostClock.now()
        var meta = SessionMeta(
            sessionId: "", created: Date(), appVersion: DeviceInfo.appVersion,
            deviceModel: "synthetic", osVersion: DeviceInfo.systemVersion, car: car,
            camera: CameraInfo(deviceType: "synthetic", width: width, height: height, fps: fps,
                               codec: "hevc", stabilization: "n/a", fieldOfView: horizontalFOV,
                               intrinsics: k),
            clock: clock, anonymization: AnonymizationInfo(status: .notApplicable), synthetic: true,
            notes: "Synthetic demo drive generated by DemoSessionBuilder (scenario: \(scenarioName)).")
        var calibrated = car
        calibrated.pitch = pitch
        calibrated.roll = 0
        meta.car = calibrated

        let recorder = try SessionRecorder(
            root: root, meta: meta,
            videoSettings: VideoSettings(width: width, height: height, bitRate: 4_000_000, expectsRealTime: false))

        // Sensors first (they are independent of the video).
        let motionRate = 100.0
        for i in 0..<Int(duration * motionRate) {
            let t = Double(i) / motionRate
            recorder.log(motionSample(t: t0 + t, relative: t))
        }
        for i in 0...Int(duration) {
            let t = Double(i)
            recorder.log(locationSample(host: t0 + t, relative: t, clock: clock))
            recorder.log(DeviceSample(t: t0 + t, thermal: .nominal, battery: 0.8, charging: true, fps: fps,
                                      framesWritten: Int(t * fps), framesDropped: 0, freeBytes: DiskSpace.free()))
        }
        for i in 0..<Int(duration * 5) {
            let t = Double(i) / 5
            recorder.log(HeadingSample(t: t0 + t, magnetic: course + 2, trueHeading: course, accuracy: 5))
        }

        // Video, and ground-truth detections at ~20 fps (2 of every 3 frames, a few missed).
        var rng = DemoRandom(seed: 42)
        let frameCount = Int(duration * fps)
        for i in 0..<frameCount {
            let t = Double(i) / fps
            let buffer = try renderFrame(at: t, intrinsics: k)
            let host = t0 + t
            try recorder.appendFrame(buffer, presentationTime: CMTime(seconds: host, preferredTimescale: 90_000),
                                     hostTime: host, exposure: 1 / 500, iso: 50, intrinsics: k)
            if writesDetections, i % 3 != 2 {
                var det: [Detection] = []
                if var b = leadBox(t, intrinsics: k), rng.uniform() > 0.04 {
                    let px = 1.2 / Double(width), py = 1.2 / Double(height)
                    b.x += rng.normal(px); b.y += rng.normal(py)
                    b.w += rng.normal(px); b.h += rng.normal(py)
                    b.p = min(0.97, 0.85 + rng.normal(0.04))
                    det.append(b)
                }
                recorder.log(DetectionFrame(t: host, i: i, ms: nil, det: det))
            }
        }
        try labels.write(to: recorder.folder)
        try await recorder.finish()
        return recorder.folder
    }

    func motionSample(t host: Double, relative t: Double) -> MotionSample {
        // Gravity for a camera pitched down by `pitch`, mount top-left (see Geometry).
        let gx = -cos(pitch), gy = 0.0, gz = -sin(pitch)
        // Core Motion user acceleration has the opposite sign of the physical acceleration.
        // Physical forward acceleration a points along device −z, so az = a / g.
        let a = egoAcceleration(t) / 9.81
        let vibration = 0.01 * sin(t * 2 * .pi * 11) + 0.006 * sin(t * 2 * .pi * 23)
        return MotionSample(t: host, qx: 0, qy: 0, qz: 0, qw: 1, gx: gx, gy: gy, gz: gz,
                            ax: vibration, ay: 0.004 * sin(t * 3), az: a + vibration,
                            rx: 0.002 * sin(t * 7), ry: 0, rz: 0)
    }

    func locationSample(host: Double, relative t: Double, clock: ClockReference) -> LocationSample {
        let s = egoDistance(t)
        let c = course * .pi / 180
        let lat = start.lat + s * cos(c) / 111_320
        let lon = start.lon + s * sin(c) / (111_320 * cos(start.lat * .pi / 180))
        return LocationSample(t: host, wall: clock.wallTime(fromHost: host), lat: lat, lon: lon, alt: 80,
                              hAcc: 4, vAcc: 6, speed: egoVelocity(t), speedAcc: 0.4, course: course,
                              courseAcc: 3)
    }

    // MARK: - Rendering

    /// Projects a road-level point (x right, y down from the camera, z forward) into the image.
    func project(x: Double, y: Double, z: Double, k: CameraIntrinsics) -> CGPoint? {
        let yc = y * cos(pitch) - z * sin(pitch)
        let zc = y * sin(pitch) + z * cos(pitch)
        guard zc > 0.1 else { return nil }
        return CGPoint(x: k.cx + k.fx * x / zc, y: k.cy + k.fy * yc / zc)
    }

    func renderFrame(at t: Double, intrinsics k: CameraIntrinsics) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard let buffer = pb else { throw DemoError.pixelBuffer }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw DemoError.context }
        // Use top-left origin like image coordinates.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx, t: t, k: k)
        return buffer
    }

    private func draw(_ ctx: CGContext, t: Double, k: CameraIntrinsics) {
        let w = CGFloat(width), h = CGFloat(height)
        let cam = car.cameraHeight
        let horizon = CGFloat(Geometry.horizonRow(pitch: pitch, intrinsics: k))

        // Sky gradient.
        let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                             colors: [rgb(0.36, 0.56, 0.80), rgb(0.80, 0.87, 0.93)] as CFArray,
                             locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: horizon), options: [])
        // Ground (grass verge).
        ctx.setFillColor(rgb(0.38, 0.47, 0.30))
        ctx.fill(CGRect(x: 0, y: horizon, width: w, height: h - horizon))

        let travelled = egoDistance(t)
        let near = 2.0, far = 250.0
        func quad(_ x0: Double, _ x1: Double, _ z0: Double, _ z1: Double, color: CGColor) {
            guard let a = project(x: x0, y: cam, z: z0, k: k), let b = project(x: x1, y: cam, z: z0, k: k),
                  let c = project(x: x1, y: cam, z: z1, k: k), let d = project(x: x0, y: cam, z: z1, k: k)
            else { return }
            ctx.setFillColor(color)
            ctx.beginPath()
            ctx.addLines(between: [a, b, c, d])
            ctx.closePath()
            ctx.fillPath()
        }

        // Pavement (sidewalk) and road: ego lane centred on x = 0, oncoming lane on the left.
        quad(1.9, 4.5, near, far, color: rgb(0.62, 0.60, 0.57))
        quad(-5.4, 1.9, near, far, color: rgb(0.27, 0.28, 0.30))
        // Solid edge lines and dashed centre line (3 m dash, 9 m gap).
        quad(1.65, 1.8, near, far, color: rgb(0.92, 0.92, 0.90))
        quad(-5.3, -5.15, near, far, color: rgb(0.92, 0.92, 0.90))
        let period = 12.0
        var z = near - travelled.truncatingRemainder(dividingBy: period)
        while z < far {
            quad(-1.83, -1.67, max(z, near), z + 3, color: rgb(0.95, 0.95, 0.92))
            z += period
        }

        // Lamp posts every 30 m on the right.
        var post = 30.0 - travelled.truncatingRemainder(dividingBy: 30.0)
        var posts: [Double] = []
        while post < 160 { posts.append(post); post += 30 }
        for pz in posts.reversed() {
            guard let base = project(x: 4.0, y: cam, z: pz, k: k),
                  let top = project(x: 4.0, y: cam - 6, z: pz, k: k) else { continue }
            let lw = max(1, CGFloat(k.fx * 0.15 / pz))
            ctx.setFillColor(rgb(0.25, 0.26, 0.28))
            ctx.fill(CGRect(x: base.x - lw / 2, y: top.y, width: lw, height: base.y - top.y))
        }

        // Lead car (rear face), 1.8 m wide, 1.5 m tall.
        let d = leadDistance(t)
        if let bl = project(x: -0.9, y: cam, z: d, k: k), let tr = project(x: 0.9, y: cam - 1.5, z: d, k: k) {
            let rect = CGRect(x: bl.x, y: tr.y, width: tr.x - bl.x, height: bl.y - tr.y)
            ctx.setFillColor(rgb(0, 0, 0, 0.35))  // shadow
            ctx.fill(CGRect(x: rect.minX - rect.width * 0.05, y: rect.maxY - rect.height * 0.04,
                            width: rect.width * 1.1, height: rect.height * 0.08))
            ctx.setFillColor(rgb(0.55, 0.08, 0.10))
            ctx.fill(rect)
            ctx.setFillColor(rgb(0.15, 0.18, 0.22))  // rear window
            ctx.fill(CGRect(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.08,
                            width: rect.width * 0.76, height: rect.height * 0.32))
            ctx.setFillColor(rgb(1.0, 0.25, 0.2))  // tail lights
            let lh = rect.height * 0.1, lw = rect.width * 0.16
            ctx.fill(CGRect(x: rect.minX + rect.width * 0.04, y: rect.minY + rect.height * 0.52, width: lw, height: lh))
            ctx.fill(CGRect(x: rect.maxX - rect.width * 0.04 - lw, y: rect.minY + rect.height * 0.52, width: lw, height: lh))
            ctx.setFillColor(rgb(0.95, 0.95, 0.95))  // number plate (white, as in Portugal)
            ctx.fill(CGRect(x: rect.midX - rect.width * 0.15, y: rect.minY + rect.height * 0.7,
                            width: rect.width * 0.3, height: rect.height * 0.09))
        }
    }

    private func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }

    enum DemoError: Error { case pixelBuffer, context }
}

/// Straight-line motion with constant-acceleration phases; speed never goes below zero (a braking
/// car stops and stays stopped).
struct Motion1D: Sendable {
    var v0: Double
    /// (start, end, acceleration) in seconds and m/s², not overlapping.
    var phases: [(Double, Double, Double)]

    func state(at t: Double) -> (x: Double, v: Double, a: Double) {
        var x = 0.0, v = v0, now = 0.0
        // Boundaries where the acceleration changes.
        var marks = phases.flatMap { [$0.0, $0.1] }.filter { $0 > 0 && $0 < t }
        marks.append(t)
        marks.sort()
        var a = 0.0
        for m in marks {
            let dt = m - now
            a = phases.first { now >= $0.0 && now < $0.1 }?.2 ?? 0
            if a < 0, v + a * dt < 0 {
                let ts = -v / a
                x += v * ts + a * ts * ts / 2
                v = 0
                a = 0
            } else {
                x += v * dt + a * dt * dt / 2
                v += a * dt
            }
            now = m
        }
        let current = v > 0 || (phases.first { t >= $0.0 && t < $0.1 }?.2 ?? 0) > 0
            ? phases.first { t >= $0.0 && t < $0.1 }?.2 ?? 0 : 0
        return (x, v, current)
    }
}

/// Deterministic noise for the demo (64-bit LCG + Box–Muller), so every build is identical.
struct DemoRandom: Sendable {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func uniform() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func normal(_ std: Double) -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return std * sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
