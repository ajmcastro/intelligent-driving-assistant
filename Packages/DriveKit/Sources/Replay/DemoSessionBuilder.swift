import CoreGraphics
import CoreMedia
import CoreText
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
        /// No lead car: a 40 km/h sign while driving at 55, then a red light the driver stops for
        /// late. Speeding and red-light alerts expected (M3).
        case roadRules = "road-rules"
        /// 90 km/h; the car drifts slowly over the right lane line and back. Lane departure
        /// expected (M3).
        case laneDrift = "lane-drift"
        /// Enter a town at 70 km/h (default limit 50), slow down over a zebra crossing, leave the
        /// town (default 90).
        case town
        /// Two junctions with arrow lights: first a red left arrow beside a green straight arrow
        /// (no alert), then a plain red beside a green right arrow (alert).
        case arrowLights = "arrow-lights"
        /// A car in the left lane moves into ours close ahead (cut-in alert, M4).
        case cutIn = "cut-in"
        /// A person waiting at the kerb crosses a zebra crossing in front of us (M4).
        case pedestrian
        /// 60 km/h past two cyclists going our way: one at the right edge of our lane (alert: we
        /// would pass under 1.5 m from it), one on the hard shoulder (no alert) (M4).
        case cyclist
        /// 70 km/h: a dog on the verge (no alert), then one standing at the edge of our lane (alert) (M4).
        case animal
        /// 40 km/h, no crossing: a child standing beside a parent at the kerb walks into the road
        /// (alert, earlier than for an adult) (M4).
        case child

        /// Menu title.
        public var title: String {
            switch self {
            case .following: "Following traffic"
            case .stoppedTraffic: "Stopped traffic ahead (alert)"
            case .leadBraking: "Car ahead brakes hard (alert)"
            case .steady: "Steady cruise"
            case .roadRules: "Speed limit and red light (alerts)"
            case .laneDrift: "Drift over the lane line (alert)"
            case .town: "Town entry, zebra crossing, town exit"
            case .arrowLights: "Arrow traffic lights (alert at the second)"
            case .cutIn: "Car cuts in from the left (alert)"
            case .pedestrian: "Pedestrian steps onto a zebra crossing (alert)"
            case .cyclist: "Passing cyclists, one too close (alert)"
            case .animal: "Dog at the edge of the lane (alert)"
            case .child: "Child walks into the road (alert)"
            }
        }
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
    /// Is there a lead car at all.
    public var hasLead = true
    /// Signs by the road: type, position along the road (m from the start), lateral position (m).
    public var signs: [(cls: SignClass, s: Double, x: Double)] = []
    /// Traffic lights: position along the road (m), lateral position (m), state, arrow.
    public var lights: [(s: Double, x: Double, state: LightState, arrow: LightArrow)] = []
    /// Zebra crossings across the whole road: position of the near edge (m) and depth (m).
    public var crossings: [(s: Double, depth: Double)] = []
    /// Stop lines across the ego lane (m along the road).
    public var stopLines: [Double] = []
    /// A slow sideways drift: start (s), duration (s), speed (m/s, positive = right). The car
    /// comes back at the same speed afterwards.
    public var drift: (start: Double, duration: Double, speed: Double)?
    /// The lead car moves sideways into our lane: start (s), duration (s), starting offset (m,
    /// negative = left). Its offset eases from `from` to 0.
    public var leadMerge: (start: Double, duration: Double, from: Double)?
    /// A person at position `s` along the road (m), standing at `x` (m, positive right) until
    /// `walkStart` (s), then walking across at `speed` (m/s, negative = to the left).
    public var pedestrian: (s: Double, x: Double, walkStart: Double, speed: Double)?
    /// Cyclists and animals: kind, position along the road at t = 0 (m), sideways position of
    /// their middle (m, positive right), forward speed (m/s).
    public var roadUsers: [RoadUser] = []

    public struct RoadUser: Sendable {
        public enum Kind: Sendable { case cyclist, dog, adult, child }
        public var kind: Kind
        public var s: Double
        public var x: Double
        public var speed: Double
        /// People on foot may walk or run across from `walkStart` (s) at `sideSpeed` (m/s,
        /// negative = to the left).
        public var walkStart: Double
        public var sideSpeed: Double
        public init(_ kind: Kind, s: Double, x: Double, speed: Double = 0, walkStart: Double = .infinity,
                    sideSpeed: Double = 0) {
            self.kind = kind
            self.s = s
            self.x = x
            self.speed = speed
            self.walkStart = walkStart
            self.sideSpeed = sideSpeed
        }

        /// Width and height (m) of what the detector boxes: a bicycle seen from behind, a dog side
        /// on, an adult (1.7 m) and a child of about six (1.15 m).
        var size: (w: Double, h: Double) {
            switch kind {
            case .cyclist: (0.6, 1.05)
            case .dog: (0.8, 0.6)
            case .adult: (0.5, 1.7)
            case .child: (0.38, 1.15)
            }
        }

        /// Sideways position (m) at time t.
        public func lateral(_ t: Double) -> Double { x + sideSpeed * max(0, t - walkStart) }

        /// Head height over body height: about 1/7.5 for adults, 1/5.5 for young children.
        var headShare: Double { kind == .child ? 0.18 : 0.13 }
    }

    /// Write ground-truth lanes, signs and lights (`road.jsonl`), like the detections.
    public var writesRoad = true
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
        case .roadRules:
            b.duration = 22
            b.hasLead = false
            b.egoSpeed = 15.3  // 55 km/h
            b.signs = [(.speedLimit40, 70, 3.0)]
            b.lights = [(235, 2.6, .red, .circle)]
            b.stopLines = [232]
            b.brakeStart = 11.5
            b.brakeDuration = 10
            b.brakeDecel = 4.0
        case .laneDrift:
            b.duration = 16
            b.hasLead = false
            b.egoSpeed = 25  // 90 km/h
            b.brakeStart = 100
            b.drift = (6, 3, 0.4)
        case .town:
            b.duration = 24
            b.hasLead = false
            b.egoSpeed = 19.4  // 70 km/h
            b.signs = [(.townEntry, 60, 3.2), (.pedestrianCrossing, 172, 3.0), (.townExit, 330, 3.2)]
            b.crossings = [(176, 4)]
            b.brakeStart = 6
            b.brakeDuration = 4
            b.brakeDecel = 1.5  // to 48 km/h
        case .cutIn:
            b.duration = 14
            b.leadSpeed = b.egoSpeed  // 50 km/h, side by side, slightly ahead
            b.leadStartDistance = 13
            b.leadMerge = (5, 2.5, -3.5)
            b.brakeStart = 100
        case .pedestrian:
            b.duration = 16
            b.hasLead = false
            b.egoSpeed = 11.1  // 40 km/h, no braking
            b.brakeStart = 100
            b.signs = [(.pedestrianCrossing, 146, 3.0)]
            b.crossings = [(150, 4)]
            // In the middle of our lane (x = 0) as the bumper reaches the crossing: 3.8 m at 1.4 m/s.
            let reach = (150 + 2 - b.car.cameraBehindBumper) / b.egoSpeed
            b.pedestrian = (152, 3.8, reach - 3.8 / 1.4, -1.4)
        case .cyclist:
            b.duration = 18
            b.hasLead = false
            b.egoSpeed = 16.7  // 60 km/h, no braking
            b.brakeStart = 100
            // Near side 1.3 m from the middle of our lane: 0.4 m from the car's side. The second
            // one's near side is 2.7 m out: 1.8 m to spare.
            b.roadUsers = [.init(.cyclist, s: 70, x: 1.6, speed: 5), .init(.cyclist, s: 180, x: 3.0, speed: 5)]
        case .animal:
            b.duration = 16
            b.hasLead = false
            b.egoSpeed = 19.4  // 70 km/h, no braking
            b.brakeStart = 100
            b.roadUsers = [.init(.dog, s: 80, x: 3.8), .init(.dog, s: 260, x: 1.2)]
        case .child:
            b.duration = 14
            b.hasLead = false
            b.egoSpeed = 11.1  // 40 km/h, no braking
            b.brakeStart = 100
            // The camera's resolution: a child's pose is only read from about 20 m.
            (b.width, b.height) = (1920, 1080)
            // Walking out at 1.5 m/s from 3.7 m: at our car's side as the bumper gets there. An
            // adult doing this gets the alert only once at the kerb (`pedOffCrossingGap`).
            let reach = (110 - b.car.cameraBehindBumper) / b.egoSpeed
            b.roadUsers = [.init(.adult, s: 110, x: 4.5),
                           .init(.child, s: 110, x: 3.7, walkStart: reach - 1.6, sideSpeed: -1.5)]
        case .arrowLights:
            b.duration = 24
            b.hasLead = false
            // The camera's resolution: arrows are only a few pixels wide.
            (b.width, b.height) = (1920, 1080)
            // The light that doesn't apply is the nearer (bigger) one at both junctions.
            b.lights = [(138, -2.0, .red, .left), (140, 2.6, .green, .straight),
                        (290, 2.6, .red, .circle), (288, 3.4, .green, .right)]
            b.stopLines = [134, 285]
            b.brakeStart = 18.6
            b.brakeDuration = 10
            b.brakeDecel = 5
        }
        return b
    }

    /// What should happen, for `labels.json`.
    public var labels: SessionLabels {
        if scenarioName == Scenario.roadRules.rawValue, let light = lights.first {
            let pass = (light.s - car.cameraBehindBumper) / egoSpeed
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["speeding"], eventTime: 11.5, lead: 0,
                      note: "55 km/h after a 40 sign: speeding alert before the driver brakes at 11.5 s."),
                .init(shouldWarn: true, kinds: ["red_light"], eventTime: pass, lead: 3,
                      note: "Red light passed \(String(format: "%.1f", pass)) s in without braking."),
                .init(shouldWarn: false, kinds: ["fcw", "brake"], note: "No car ahead: no forward warning."),
            ])
        }
        if scenarioName == Scenario.arrowLights.rawValue, let red = lights.first(where: { $0.arrow == .circle }) {
            let first = ((lights.map(\.s).min() ?? 0) - car.cameraBehindBumper) / egoSpeed
            let pass = (red.s - car.cameraBehindBumper) / egoSpeed
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: false, kinds: ["red_light"], to: first + 1,
                      note: "Going straight on green; the red is a left arrow."),
                .init(shouldWarn: true, kinds: ["red_light"], eventTime: pass, lead: 2.5, from: first + 1,
                      note: "Plain red beside a green right arrow, passed \(String(format: "%.1f", pass)) s in without braking."),
                .init(shouldWarn: false, kinds: ["fcw", "brake", "stop_sign"], note: "Nothing else."),
            ])
        }
        if scenarioName == Scenario.town.rawValue, let crossing = crossings.first {
            let pass = (0..<Int(duration * 20)).map { Double($0) / 20 }
                .first { egoDistance($0) + car.cameraBehindBumper >= crossing.s } ?? duration
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["speeding"], eventTime: brakeStart, lead: 0,
                      note: "70 km/h past the town entry panel (default limit 50)."),
                .init(shouldWarn: true, kinds: ["crossing"], eventTime: pass, lead: 2,
                      note: "Zebra crossing reached \(String(format: "%.1f", pass)) s in."),
                .init(shouldWarn: false, kinds: ["speeding"], from: brakeStart + brakeDuration + 1,
                      note: "48 km/h in town, then 90 after the exit panel: no speeding."),
                .init(shouldWarn: false, kinds: ["fcw", "brake", "red_light", "stop_sign"], note: "Nothing else."),
            ])
        }
        if scenarioName == Scenario.cutIn.rawValue, let m = leadMerge {
            // When it is half in our lane (its centre at our car's side): the alert comes as it
            // crosses in, not before (see `RiskRules.Config.cutInHorizon`).
            let enters = (0..<Int(duration * 100)).map { Double($0) / 100 }
                .first { leadLateral($0) > -car.width / 2 } ?? duration
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["cut_in"], eventTime: enters, lead: 0,
                      note: "Car moves in from the left lane \(m.start)–\(m.start + m.duration) s, 13 m ahead."),
                .init(shouldWarn: false, kinds: ["fcw", "brake", "lead_braking"], note: "Same speed: nothing to brake for."),
            ])
        }
        if scenarioName == Scenario.pedestrian.rawValue, let p = pedestrian {
            // Their near side (25 cm from their middle) reaches our car's side.
            let enters = p.walkStart + (abs(p.x) - 0.25 - car.width / 2) / abs(p.speed)
            let atCrossing = ((crossings.first?.s ?? p.s) - car.cameraBehindBumper) / egoSpeed
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["pedestrian"], eventTime: enters, lead: 1,
                      note: "Person crosses from the right kerb from \(String(format: "%.1f", p.walkStart)) s, in front of the car \(String(format: "%.1f", enters)) s in."),
                .init(shouldWarn: false, kinds: ["pedestrian"], to: p.walkStart,
                      note: "Standing at the kerb: no alert."),
                .init(shouldWarn: true, kinds: ["pedestrian_waiting"], eventTime: atCrossing, lead: 2.5,
                      note: "Waiting at the kerb of the zebra crossing while we keep 40 km/h: a caution in time to slow (bumper at the crossing \(String(format: "%.1f", atCrossing)) s in)."),
            ])
        }
        if scenarioName == Scenario.cyclist.rawValue, roadUsers.count == 2 {
            let pass = roadUsers.map { (($0.s - car.cameraBehindBumper) / (egoSpeed - $0.speed)) }
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["cyclist"], eventTime: pass[0], lead: 2, to: pass[0] + 1,
                      note: "Cyclist at the right edge of our lane, passed \(String(format: "%.1f", pass[0])) s in with 0.4 m to spare."),
                .init(shouldWarn: false, kinds: ["cyclist"], from: pass[0] + 1,
                      note: "Cyclist on the hard shoulder: 1.8 m to spare."),
                .init(shouldWarn: false, kinds: ["fcw", "brake"], note: "Nothing in our path."),
            ])
        }
        if scenarioName == Scenario.animal.rawValue, roadUsers.count == 2 {
            let pass = roadUsers.map { ($0.s - car.cameraBehindBumper) / egoSpeed }
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: false, kinds: ["animal"], to: pass[0] + 0.5, note: "Dog on the verge."),
                .init(shouldWarn: true, kinds: ["animal"], eventTime: pass[1], lead: 2.5, from: pass[0] + 0.5,
                      note: "Dog standing at the edge of our lane, reached \(String(format: "%.1f", pass[1])) s in."),
            ])
        }
        if scenarioName == Scenario.child.rawValue, let c = roadUsers.first(where: { $0.kind == .child }) {
            // Their near side reaches our car's side.
            let enters = c.walkStart + (c.x - c.size.w / 2 - car.width / 2) / abs(c.sideSpeed)
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["pedestrian"], eventTime: enters, lead: 0.8,
                      note: "Child walks out from beside a parent \(String(format: "%.1f", c.walkStart)) s in, no crossing; in front of the car \(String(format: "%.1f", enters)) s in."),
                .init(shouldWarn: false, kinds: ["pedestrian"], to: c.walkStart, note: "Standing at the kerb: no alert."),
            ])
        }
        if scenarioName == Scenario.laneDrift.rawValue, let d = drift {
            // The car's side 30 cm over the right line.
            let over = d.start + (1.725 - car.width / 2 + 0.3) / d.speed
            return SessionLabels(scenario: scenarioName, expectations: [
                .init(shouldWarn: true, kinds: ["lane_departure"], eventTime: over, lead: 0.3,
                      note: "Drifting right at \(d.speed) m/s from \(d.start) s."),
                .init(shouldWarn: false, kinds: ["fcw", "brake", "speeding"], note: "Nothing else."),
            ])
        }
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
        guard hasLead else { return nil }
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

    /// Camera's sideways position (m, positive right) from `drift`.
    public func egoLateral(_ t: Double) -> Double {
        guard let d = drift, t > d.start else { return 0 }
        let u = t - d.start
        let peak = d.speed * d.duration
        if u <= d.duration { return d.speed * u }
        let back = peak - d.speed * (u - d.duration)
        return back * peak > 0 ? back : 0
    }

    /// The lead car's sideways offset (m, positive right) from `leadMerge`.
    public func leadLateral(_ t: Double) -> Double {
        guard let m = leadMerge else { return 0 }
        let u = min(max((t - m.start) / m.duration, 0), 1)
        return m.from * (1 - u * u * (3 - 2 * u))  // smoothstep: eases in and out
    }

    /// The person's sideways position (m, positive right) at time t, from `pedestrian`.
    public func pedestrianLateral(_ t: Double) -> Double? {
        guard let p = pedestrian else { return nil }
        return p.x + p.speed * max(0, t - p.walkStart)
    }

    /// The person's box (0.5 m wide, 1.7 m tall) in the image at time t, or nil when off-image.
    public func pedestrianBox(_ t: Double, intrinsics k: CameraIntrinsics) -> Detection? {
        guard let p = pedestrian, let x = pedestrianLateral(t) else { return nil }
        let d = p.s - egoDistance(t), lat = egoLateral(t)
        guard d > 2.5, let bl = project(x: x - 0.25 - lat, y: car.cameraHeight, z: d, k: k),
              let tr = project(x: x + 0.25 - lat, y: car.cameraHeight - 1.7, z: d, k: k)
        else { return nil }
        let W = Double(width), H = Double(height)
        let x0 = max(0, bl.x / W), x1 = min(1, tr.x / W), y0 = max(0, tr.y / H), y1 = min(1, bl.y / H)
        guard x1 > x0, y1 > y0 else { return nil }
        return Detection(cls: .person, p: 0.85, x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }

    /// A cyclist's or animal's box at time t (normalised), or nil when too close or off-image.
    /// For a cyclist also the rider's (0.5 m wide, from 0.5 to 1.75 m above the road).
    public func roadUserBoxes(_ u: RoadUser, _ t: Double, intrinsics k: CameraIntrinsics) -> [Detection] {
        let d = u.s + u.speed * t - egoDistance(t), x = u.lateral(t) - egoLateral(t), cam = car.cameraHeight
        let W = Double(width), H = Double(height)
        func box(_ cls: ObjectClass, _ hw: Double, _ bottom: Double, _ top: Double) -> Detection? {
            guard d > 2.5, let bl = project(x: x - hw, y: cam - bottom, z: d, k: k),
                  let tr = project(x: x + hw, y: cam - top, z: d, k: k) else { return nil }
            let x0 = max(0, bl.x / W), x1 = min(1, tr.x / W), y0 = max(0, tr.y / H), y1 = min(1, bl.y / H)
            guard x1 > x0, y1 > y0 else { return nil }
            return Detection(cls: cls, p: 0.85, x: x0, y: y0, w: x1 - x0, h: y1 - y0)
        }
        switch u.kind {
        case .cyclist: return [box(.bicycle, 0.3, 0, 1.05), box(.person, 0.25, 0.5, 1.75)].compactMap { $0 }
        case .dog: return [box(.animal, 0.4, 0, 0.6)].compactMap { $0 }
        case .adult, .child: return [box(.person, u.size.w / 2, 0, u.size.h)].compactMap { $0 }
        }
    }

    /// Distance from the camera to the rear of the lead car at time t.
    public func leadDistance(_ t: Double) -> Double {
        leadStartDistance + leadMotion.state(at: t).x - egoDistance(t)
    }

    /// The lead car's box in the image at time t (normalised), or nil when too close or off-image.
    public func leadBox(_ t: Double, intrinsics k: CameraIntrinsics) -> Detection? {
        let d = leadDistance(t)
        let cam = car.cameraHeight, lat = egoLateral(t) - leadLateral(t)
        guard hasLead, d > 2.5, let bl = project(x: -0.9 - lat, y: cam, z: d, k: k),
              let tr = project(x: 0.9 - lat, y: cam - 1.5, z: d, k: k)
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
                if var b = pedestrianBox(t, intrinsics: k), rng.uniform() > 0.04 {
                    let px = 1.2 / Double(width), py = 1.2 / Double(height)
                    b.x += rng.normal(px); b.y += rng.normal(py)
                    b.w += rng.normal(px); b.h += rng.normal(py)
                    b.p = min(0.95, 0.8 + rng.normal(0.04))
                    det.append(b)
                }
                for u in roadUsers {
                    for var b in roadUserBoxes(u, t, intrinsics: k) where rng.uniform() > 0.04 {
                        let px = 1.2 / Double(width), py = 1.2 / Double(height)
                        b.x += rng.normal(px); b.y += rng.normal(py)
                        b.w += rng.normal(px); b.h += rng.normal(py)
                        b.p = min(0.95, 0.75 + rng.normal(0.05))
                        det.append(b)
                    }
                }
                recorder.log(DetectionFrame(t: host, i: i, ms: nil, det: det))
            }
            if writesRoad, i % 3 != 2 {
                recorder.log(roadFrame(t, host: host, index: i, intrinsics: k))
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
        let lat = egoLateral(t)
        func project(x: Double, y: Double, z: Double, k: CameraIntrinsics) -> CGPoint? {
            self.project(x: x - lat, y: y, z: z, k: k)
        }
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

        // Zebra crossings (50 cm bars every metre) and stop lines (40 cm).
        for c in crossings {
            let z = c.s - travelled
            guard z + c.depth > near, z < far else { continue }
            var x = -5.3
            while x + 0.5 <= 1.8 {
                quad(x, x + 0.5, max(z, near), z + c.depth, color: rgb(0.93, 0.93, 0.9))
                x += 1
            }
        }
        for s in stopLines {
            let z = s - travelled
            guard z + 0.4 > near, z < far else { continue }
            quad(-1.75, 1.65, max(z, near), z + 0.4, color: rgb(0.95, 0.95, 0.92))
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

        drawSignsAndLights(ctx, t: t, k: k, project: project)

        // Pedestrian: legs, body and head, 1.7 m tall; legs swing while walking.
        if let p = pedestrian, let x = pedestrianLateral(t), p.s - travelled > near,
           let foot = project(x: x, y: cam, z: p.s - travelled, k: k),
           let top = project(x: x, y: cam - 1.7, z: p.s - travelled, k: k) {
            let hgt = foot.y - top.y, wid = hgt * 0.5 / 1.7
            let walking = t > p.walkStart
            let swing = walking ? sin((t - p.walkStart) * 2 * .pi * 0.9) * wid * 0.35 : 0
            ctx.setFillColor(rgb(0.12, 0.14, 0.25))  // legs
            ctx.fill(CGRect(x: foot.x - wid * 0.3 + swing, y: foot.y - hgt * 0.47, width: wid * 0.22, height: hgt * 0.47))
            ctx.fill(CGRect(x: foot.x + wid * 0.08 - swing, y: foot.y - hgt * 0.47, width: wid * 0.22, height: hgt * 0.47))
            ctx.setFillColor(rgb(0.85, 0.55, 0.1))  // coat
            ctx.fill(CGRect(x: foot.x - wid / 2, y: top.y + hgt * 0.14, width: wid, height: hgt * 0.42))
            ctx.setFillColor(rgb(0.86, 0.7, 0.58))  // head
            ctx.fillEllipse(in: CGRect(x: foot.x - hgt * 0.065, y: top.y, width: hgt * 0.13, height: hgt * 0.14))
        }

        // Cyclists (wheel, frame, rider), dogs (body, legs, head) and people, furthest first.
        for u in roadUsers.sorted(by: { $0.s + $0.speed * t > $1.s + $1.speed * t }) {
            let z = u.s + u.speed * t - travelled
            guard z > near, let foot = project(x: u.lateral(t), y: cam, z: z, k: k) else { continue }
            let m = CGFloat(k.fx / z)  // pixels per metre at that distance
            switch u.kind {
            case .cyclist:
                ctx.setFillColor(rgb(0.08, 0.08, 0.08))  // rear wheel, seen edge on
                ctx.fill(CGRect(x: foot.x - 0.03 * m, y: foot.y - 0.68 * m, width: 0.06 * m, height: 0.68 * m))
                ctx.setFillColor(rgb(0.1, 0.35, 0.75))  // frame and handlebar
                ctx.fill(CGRect(x: foot.x - 0.3 * m, y: foot.y - 1.05 * m, width: 0.6 * m, height: 0.05 * m))
                ctx.fill(CGRect(x: foot.x - 0.04 * m, y: foot.y - 0.95 * m, width: 0.08 * m, height: 0.4 * m))
                ctx.setFillColor(rgb(0.15, 0.15, 0.2))  // legs
                ctx.fill(CGRect(x: foot.x - 0.2 * m, y: foot.y - 0.95 * m, width: 0.12 * m, height: 0.5 * m))
                ctx.fill(CGRect(x: foot.x + 0.08 * m, y: foot.y - 0.95 * m, width: 0.12 * m, height: 0.5 * m))
                ctx.setFillColor(rgb(0.75, 0.9, 0.1))  // hi-vis jacket
                ctx.fill(CGRect(x: foot.x - 0.24 * m, y: foot.y - 1.55 * m, width: 0.48 * m, height: 0.6 * m))
                ctx.setFillColor(rgb(0.9, 0.9, 0.92))  // helmet
                ctx.fillEllipse(in: CGRect(x: foot.x - 0.11 * m, y: foot.y - 1.77 * m, width: 0.22 * m, height: 0.22 * m))
            case .dog:
                ctx.setFillColor(rgb(0.45, 0.3, 0.15))
                ctx.fill(CGRect(x: foot.x - 0.35 * m, y: foot.y - 0.5 * m, width: 0.6 * m, height: 0.22 * m))  // body
                for lx in [-0.33, -0.2, 0.08, 0.2] {
                    ctx.fill(CGRect(x: foot.x + lx * m, y: foot.y - 0.3 * m, width: 0.06 * m, height: 0.3 * m))
                }
                ctx.fill(CGRect(x: foot.x + 0.2 * m, y: foot.y - 0.6 * m, width: 0.2 * m, height: 0.17 * m))  // head
            case .adult, .child:
                let (w, h) = (CGFloat(u.size.w) * m, CGFloat(u.size.h) * m), head = CGFloat(u.headShare) * h
                let swing = t > u.walkStart ? sin((t - u.walkStart) * 2 * .pi * 1.4) * w * 0.35 : 0
                ctx.setFillColor(rgb(0.12, 0.14, 0.25))  // legs
                ctx.fill(CGRect(x: foot.x - w * 0.3 + swing, y: foot.y - h * 0.47, width: w * 0.22, height: h * 0.47))
                ctx.fill(CGRect(x: foot.x + w * 0.08 - swing, y: foot.y - h * 0.47, width: w * 0.22, height: h * 0.47))
                ctx.setFillColor(u.kind == .child ? rgb(0.95, 0.3, 0.45) : rgb(0.3, 0.45, 0.3))  // coat
                ctx.fill(CGRect(x: foot.x - w / 2, y: foot.y - h + head, width: w, height: h * 0.53 - head))
                ctx.setFillColor(rgb(0.86, 0.7, 0.58))  // head
                ctx.fillEllipse(in: CGRect(x: foot.x - head * 0.45, y: foot.y - h, width: head * 0.9, height: head))
            }
        }

        // Lead car (rear face), 1.8 m wide, 1.5 m tall.
        let d = leadDistance(t)
        let ll = leadLateral(t)
        if hasLead, let bl = project(x: -0.9 + ll, y: cam, z: d, k: k), let tr = project(x: 0.9 + ll, y: cam - 1.5, z: d, k: k) {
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

    /// Sign plates (red ring, white disc, black number) and traffic-light heads on poles.
    private func drawSignsAndLights(_ ctx: CGContext, t: Double, k: CameraIntrinsics,
                                    project: (Double, Double, Double, CameraIntrinsics) -> CGPoint?) {
        let cam = car.cameraHeight
        let travelled = egoDistance(t)
        func pole(_ x: Double, _ z: Double, top: Double) {
            guard let base = project(x, cam, z, k), let tp = project(x, cam - top, z, k) else { return }
            let lw = max(1, CGFloat(k.fx * 0.08 / z))
            ctx.setFillColor(rgb(0.45, 0.46, 0.48))
            ctx.fill(CGRect(x: base.x - lw / 2, y: tp.y, width: lw, height: base.y - tp.y))
        }
        for sign in signs {
            let z = sign.s - travelled
            guard z > 2, z < 200, let c = project(sign.x, cam - Self.signHeight, z, k) else { continue }
            pole(sign.x, z, top: Self.signHeight)
            let (pw, ph) = Self.plate(sign.cls)
            let sx = CGFloat(k.fx * pw / 2 / z), sy = CGFloat(k.fy * ph / 2 / z)
            if sign.cls == .townEntry || sign.cls == .townExit {
                let rect = CGRect(x: c.x - sx, y: c.y - sy, width: 2 * sx, height: 2 * sy)
                ctx.setFillColor(rgb(0.1, 0.1, 0.1))
                ctx.fill(rect)
                ctx.setFillColor(rgb(0.96, 0.96, 0.94))
                ctx.fill(rect.insetBy(dx: sy * 0.12, dy: sy * 0.12))
                if sy > 3 {  // the town name
                    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, sy * 0.95, nil)
                    let text = NSAttributedString(string: "SINTRA", attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(0.08, 0.08, 0.08),
                    ])
                    let line = CTLineCreateWithAttributedString(text)
                    let bounds = CTLineGetImageBounds(line, ctx)
                    ctx.saveGState()
                    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)  // the context is flipped
                    ctx.textPosition = CGPoint(x: c.x - bounds.width / 2 - bounds.minX, y: c.y + bounds.height / 2)
                    CTLineDraw(line, ctx)
                    ctx.restoreGState()
                }
                if sign.cls == .townExit {
                    ctx.setStrokeColor(rgb(0.78, 0.06, 0.12))
                    ctx.setLineWidth(max(1, sy * 0.3))
                    ctx.strokeLineSegments(between: [CGPoint(x: rect.minX + sx * 0.1, y: rect.maxY - sy * 0.15),
                                                     CGPoint(x: rect.maxX - sx * 0.1, y: rect.minY + sy * 0.15)])
                }
                continue
            }
            if sign.cls == .pedestrianCrossing {
                let rect = CGRect(x: c.x - sx, y: c.y - sy, width: 2 * sx, height: 2 * sy)
                ctx.setFillColor(rgb(0.0, 0.32, 0.63))
                ctx.fill(rect)
                ctx.setFillColor(rgb(0.96, 0.96, 0.94))
                ctx.beginPath()
                ctx.addLines(between: [CGPoint(x: rect.midX, y: rect.minY + sy * 0.25),
                                       CGPoint(x: rect.maxX - sx * 0.2, y: rect.maxY - sy * 0.25),
                                       CGPoint(x: rect.minX + sx * 0.2, y: rect.maxY - sy * 0.25)])
                ctx.closePath()
                ctx.fillPath()
                // A walking figure: head, body and a stride.
                ctx.setFillColor(rgb(0.08, 0.08, 0.08))
                let u = sy * 0.12
                ctx.fillEllipse(in: CGRect(x: rect.midX - u * 0.9, y: rect.midY - u * 2.6, width: u * 1.8, height: u * 1.8))
                ctx.setStrokeColor(rgb(0.08, 0.08, 0.08))
                ctx.setLineWidth(max(1, u * 0.9))
                ctx.strokeLineSegments(between: [
                    CGPoint(x: rect.midX, y: rect.midY - u * 0.8), CGPoint(x: rect.midX, y: rect.midY + u * 1.6),
                    CGPoint(x: rect.midX, y: rect.midY + u * 1.6), CGPoint(x: rect.midX - u * 1.4, y: rect.midY + u * 3.4),
                    CGPoint(x: rect.midX, y: rect.midY + u * 1.6), CGPoint(x: rect.midX + u * 1.4, y: rect.midY + u * 3.4),
                    CGPoint(x: rect.midX - u * 1.4, y: rect.midY), CGPoint(x: rect.midX + u * 1.4, y: rect.midY - u * 0.4),
                ])
                continue
            }
            let r = CGFloat(k.fx * Self.signSize / 2 / z)
            ctx.setFillColor(rgb(0.78, 0.06, 0.12))
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            ctx.setFillColor(rgb(0.96, 0.96, 0.94))
            ctx.fillEllipse(in: CGRect(x: c.x - r * 0.78, y: c.y - r * 0.78, width: 1.56 * r, height: 1.56 * r))
            if let v = sign.cls.speedLimit, r > 4 {
                let font = CTFontCreateWithName("Helvetica-Bold" as CFString, r * 0.9, nil)
                let text = NSAttributedString(string: "\(v)", attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): rgb(0.08, 0.08, 0.08),
                ])
                let line = CTLineCreateWithAttributedString(text)
                let bounds = CTLineGetImageBounds(line, ctx)
                ctx.saveGState()
                ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)  // the context is flipped
                ctx.textPosition = CGPoint(x: c.x - bounds.width / 2 - bounds.minX, y: c.y + bounds.height / 2)
                CTLineDraw(line, ctx)
                ctx.restoreGState()
            }
        }
        for light in lights {
            let z = light.s - travelled
            guard z > 2, z < 200, let tl = project(light.x - 0.175, cam - Self.lightTop, z, k),
                  let br = project(light.x + 0.175, cam - Self.lightTop + 1.0, z, k) else { continue }
            pole(light.x, z, top: Self.lightTop - 1.0)
            let rect = CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
            ctx.setFillColor(rgb(0.1, 0.1, 0.1))
            ctx.fill(rect)
            let lamp = rect.width * 0.7
            for (k, state) in [LightState.red, .yellow, .green].enumerated() {
                let cy = rect.minY + rect.height * (CGFloat(k) + 0.5) / 3
                let on = state == light.state
                // Unlit lamps are almost black, as in photos; coloured ones look lit to the light models.
                let colour = switch state {
                case .red: on ? rgb(1, 0.15, 0.1) : rgb(0.09, 0.05, 0.05)
                case .yellow: on ? rgb(1, 0.75, 0.1) : rgb(0.09, 0.08, 0.05)
                default: on ? rgb(0.2, 1, 0.5) : rgb(0.05, 0.08, 0.07)
                }
                ctx.setFillColor(colour)
                let disc = CGRect(x: rect.midX - lamp / 2, y: cy - lamp / 2, width: lamp, height: lamp)
                guard on, light.arrow != .circle else {
                    ctx.fillEllipse(in: disc)
                    continue
                }
                // Red and amber: a black arrow on the lit disc. Green: a green arrow on black.
                if state != .green {
                    ctx.fillEllipse(in: disc)
                    ctx.setFillColor(rgb(0.05, 0.05, 0.05))
                }
                drawArrow(ctx, light.arrow, in: disc)
            }
        }
    }

    /// A light's arrow in the current fill colour (the context's y axis points down).
    private func drawArrow(_ ctx: CGContext, _ arrow: LightArrow, in r: CGRect) {
        let angles: [CGFloat] = switch arrow {
        case .circle: []
        case .straight: [0]
        case .left: [-.pi / 2]
        case .right: [.pi / 2]
        case .straightLeft: [0, -.pi / 2]
        case .straightRight: [0, .pi / 2]
        }
        let u = r.width / 2
        for a in angles {
            ctx.saveGState()
            ctx.translateBy(x: r.midX, y: r.midY)
            ctx.rotate(by: a)
            ctx.addLines(between: [(-0.14, 0.75), (-0.14, -0.1), (-0.55, -0.1), (0, -0.8), (0.55, -0.1), (0.14, -0.1),
                                   (0.14, 0.75)].map { CGPoint(x: $0.0 * u, y: $0.1 * u) })
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    static let signHeight = 2.2, signSize = 0.7, lightTop = 4.0

    /// Plate width and height (m) as drawn.
    static func plate(_ cls: SignClass) -> (Double, Double) {
        switch cls {
        case .townEntry, .townExit: (1.6, 0.6)
        default: (signSize, signSize)
        }
    }

    /// Ground-truth road features at time t, like the lane segmenter, sign and light models would
    /// report them (image space, normalised).
    public func roadFrame(_ t: Double, host: Double, index: Int?, intrinsics k: CameraIntrinsics) -> RoadFrame {
        let cam = car.cameraHeight, lat = egoLateral(t), travelled = egoDistance(t)
        let W = Double(width), H = Double(height)
        func norm(_ p: CGPoint) -> [Double] { [(p.x / W * 10_000).rounded() / 10_000, (p.y / H * 10_000).rounded() / 10_000] }
        func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, z: Double) -> (Double, Double, Double, Double)? {
            guard let a = project(x: x0 - lat, y: y0, z: z, k: k), let b = project(x: x1 - lat, y: y1, z: z, k: k) else {
                return nil
            }
            let bx0 = max(0, a.x / W), by0 = max(0, a.y / H), bx1 = min(1, b.x / W), by1 = min(1, b.y / H)
            guard bx1 > bx0, by1 > by0 else { return nil }
            return (bx0, by0, bx1 - bx0, by1 - by0)
        }
        var frame = RoadFrame(t: host, i: index)
        // The ego lane's lines (dashed centre on the left, solid edge on the right) and the far edge.
        for x in [-1.75, 1.725, -5.225] {
            let pts = stride(from: 4.0, through: 50, by: 3).compactMap { z in project(x: x - lat, y: cam, z: z, k: k) }
                .filter { $0.x >= 0 && $0.x < W && $0.y >= 0 && $0.y < H }.map(norm)
            if pts.count >= 4 { frame.lanes.append(LanePolyline(pts: pts, p: 0.8)) }
        }
        for sign in signs {
            let z = sign.s - travelled
            let (pw, ph) = Self.plate(sign.cls)
            let y = cam - Self.signHeight
            guard z > 3, let b = box(sign.x - pw / 2, y - ph / 2, sign.x + pw / 2, y + ph / 2, z: z),
                  b.3 * H >= 12 else { continue }
            frame.signs.append(SignDetection(cls: sign.cls, p: 0.92, pd: 0.8, x: b.0, y: b.1, w: b.2, h: b.3))
        }
        // Crossings and stop lines as the marking finder would report them (edges, left end first).
        var markings: [RoadMarking] = []
        func edge(_ x0: Double, _ x1: Double, _ z: Double) -> [[Double]]? {
            guard z > 3, let a = project(x: x0 - lat, y: cam, z: z, k: k), let b = project(x: x1 - lat, y: cam, z: z, k: k),
                  a.y < H, a.y > 0 else { return nil }
            return [[max(0, min(1, (a.x / W * 10_000).rounded() / 10_000)), (a.y / H * 10_000).rounded() / 10_000],
                    [max(0, min(1, (b.x / W * 10_000).rounded() / 10_000)), (b.y / H * 10_000).rounded() / 10_000]]
        }
        for c in crossings {
            let z = c.s - travelled
            guard z < 45, let n = edge(-5.3, 1.8, z), let f = edge(-5.3, 1.8, z + c.depth) else { continue }
            markings.append(RoadMarking(kind: .crossing, p: 0.85, near: n, far: f))
        }
        for s in stopLines {
            let z = s - travelled
            guard z < 40, let n = edge(-1.75, 1.65, z + 0.2) else { continue }
            markings.append(RoadMarking(kind: .stopLine, p: 0.8, near: n))
        }
        frame.markings = markings.isEmpty ? nil : markings
        for light in lights {
            let z = light.s - travelled
            guard z > 3, let b = box(light.x - 0.175, cam - Self.lightTop, light.x + 0.175, cam - Self.lightTop + 1, z: z),
                  b.3 * H >= 8 else { continue }
            // Like the app's reader, the arrow is only known once the light is big enough.
            let readable = b.3 * H >= 28
            frame.lights.append(LightDetection(state: light.state, p: 0.9, x: b.0, y: b.1, w: b.2, h: b.3,
                                               arrow: readable ? light.arrow : nil, arrowP: readable ? 0.9 : nil))
        }
        // Body poses of the people on foot, as the pose reader gives them.
        let poses = roadUsers.filter { $0.kind == .adult || $0.kind == .child }.compactMap { u -> PoseReading? in
            guard let b = roadUserBoxes(u, t, intrinsics: k).first, b.h * H >= 40 else { return nil }
            return Self.pose(u, box: b)
        }
        if !poses.isEmpty { frame.poses = poses }
        return frame
    }

    /// A person facing the camera, joints in box units. Eyes-to-ankles is about 7 times
    /// eyes-to-neck for an adult and 5 for a young child (`ChildEstimator`).
    static func pose(_ u: RoadUser, box b: Detection) -> PoseReading {
        let eye = u.headShare * 0.5, ankle = 0.97
        let neck = eye + (ankle - eye) / (u.kind == .child ? 5.0 : 7.0)
        let hip = 0.52, knee = 0.75
        func j(_ x: Double, _ y: Double) -> [Double] { [x, y, 0.8] }
        return PoseReading(p: 0.9, x: b.x, y: b.y, w: b.w, h: b.h, j: [
            "nose": j(0.5, eye + 0.02), "leftEye": j(0.56, eye), "rightEye": j(0.44, eye),
            "leftEar": j(0.64, eye + 0.01), "rightEar": j(0.36, eye + 0.01), "neck": j(0.5, neck),
            "leftShoulder": j(0.82, neck), "rightShoulder": j(0.18, neck),
            "leftHip": j(0.66, hip), "rightHip": j(0.34, hip), "root": j(0.5, hip),
            "leftKnee": j(0.64, knee), "rightKnee": j(0.36, knee),
            "leftAnkle": j(0.62, ankle), "rightAnkle": j(0.38, ankle),
        ])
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
