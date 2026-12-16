import DriveCore
import DriveUI
import RealityKit
import SwiftUI

/// 3D view of the road from behind the car (docs/09-ui-ux.md §9.3 B): the ego car, the path it is
/// about to drive along, and every tracked road user placed at its estimated distance and
/// lateral position, coloured by class or by alert severity.
///
/// The world model updates ~20 times a second; objects glide to each new position (a RealityKit
/// *system* smooths them every rendered frame), so the scene stays fluid at 60 fps.
///
/// Scene frame (shared with `CarSceneView`): metres, y up, the car's nose towards −z, the car
/// centred on the origin. A point `distance` ahead of the phone's camera is at
/// `z = phone.z − distance`; positive lateral (right) is +x.
public struct RoadSceneView: View {
    @Environment(\.driveTheme) private var theme
    var scene: RoadScene?
    var profile: CarProfile
    var compact: Bool
    var quality: SceneQuality

    /// - Parameters:
    ///   - compact: framing for the small picture-in-picture panel (closer, tighter).
    ///   - quality: `reduced` on a warm device (`SceneQuality.forThermal`); can change while shown.
    public init(scene: RoadScene?, profile: CarProfile, compact: Bool = false, quality: SceneQuality = .full) {
        self.scene = scene
        self.profile = profile
        self.compact = compact
        self.quality = quality
    }

    public var body: some View {
        RealityView { content in
            RoadSceneSystems.registerOnce()
            content.camera = .virtual
            let world = Entity()
            world.name = RoadSceneBuilder.worldName
            world.addChild(RoadSceneBuilder.road())
            world.addChild(RoadSceneBuilder.lanes())
            let objects = Entity()
            objects.name = RoadSceneBuilder.objectsName
            world.addChild(objects)
            let path = Entity()
            path.name = RoadSceneBuilder.pathName
            world.addChild(path)
            let detected = Entity()
            detected.name = RoadSceneBuilder.detectedLanesName
            world.addChild(detected)
            let markings = Entity()
            markings.name = RoadSceneBuilder.markingsName
            world.addChild(markings)

            let sun = DirectionalLight()
            sun.light.intensity = 2400
            sun.look(at: .zero, from: [3, 7, 5], relativeTo: nil)
            let fill = DirectionalLight()
            fill.light.intensity = 1200
            fill.light.color = .init(red: 0.6, green: 0.75, blue: 1, alpha: 1)
            fill.look(at: .zero, from: [-4, 4, -6], relativeTo: nil)

            let camera = PerspectiveCamera()
            camera.name = RoadSceneBuilder.cameraName
            RoadSceneBuilder.frame(camera, compact: compact, profile: profile)
            content.add(world)
            content.add(sun)
            content.add(fill)
            content.add(camera)
            if let scene { RoadSceneBuilder.apply(scene, to: world, profile: profile, theme: theme, quality: quality) }

            // RealityView shows nothing until this closure returns, so the car (a large file, or
            // a mesh built on the fly) is added by a separate task once it is ready.
            let studio = StylisedCar.studioLight()
            studio?.name = RoadSceneBuilder.studioName
            if let studio { content.add(studio) }
            RoadSceneBuilder.placeCar(in: world, profile: profile, quality: quality, studio: studio)
        } update: { content in
            // The same view can move between the small panel and the full screen.
            if let camera = content.entities.first(where: { $0.name == RoadSceneBuilder.cameraName }) as? PerspectiveCamera {
                RoadSceneBuilder.frame(camera, compact: compact, profile: profile)
            }
            guard let world = content.entities.first(where: { $0.name == RoadSceneBuilder.worldName }) else { return }
            if world.components[EgoCarComponent.self]?.quality != quality {
                let studio = content.entities.first { $0.name == RoadSceneBuilder.studioName }
                RoadSceneBuilder.placeCar(in: world, profile: profile, quality: quality, studio: studio)
            }
            RoadSceneBuilder.apply(scene ?? RoadScene(objects: [], cameraHeight: profile.cameraHeight, pitch: 0),
                                   to: world, profile: profile, theme: theme, quality: quality)
        }
    }
}

/// Builds and updates the entities of `RoadSceneView`.
@MainActor
enum RoadSceneBuilder {
    static let worldName = "road-world"
    static let objectsName = "objects"
    static let pathName = "ego-path"
    static let lanesName = "lanes"
    static let detectedLanesName = "detected-lanes"
    static let markingsName = "markings"
    static let cameraName = "chase-camera"
    /// Where the scene ends ahead of the car (m).
    static let far: Float = 150

    /// Chase camera: high enough that the car ahead stays visible over the ego car; closer and
    /// tighter in the small panel.
    static func frame(_ camera: PerspectiveCamera, compact: Bool, profile: CarProfile) {
        let rear = Float(profile.length) / 2
        if compact {
            camera.camera.fieldOfViewInDegrees = 44
            camera.look(at: [0, 0, -20], from: [0, 5.0, rear + 7.5], relativeTo: nil)
        } else {
            camera.camera.fieldOfViewInDegrees = 42
            camera.look(at: [0, 0, -24], from: [0, 5.5, rear + 9.0], relativeTo: nil)
        }
    }

    // MARK: - Ego car

    private static var cars: [String: Entity] = [:]
    static let egoCarName = "ego-car"
    static let studioName = "studio-light"

    /// The ego car, built or loaded once per profile (and quality) and cloned for each view. At
    /// reduced quality always the simple built car, never the bought model.
    static func car(for profile: CarProfile, quality: SceneQuality = .full) async -> Entity {
        let key = "\(profile.id)|\(quality.rawValue)"
        if let c = cars[key] { return c.clone(recursive: true) }
        let car = quality == .full ? (await CarModel.load(profile: profile) ?? StylisedCar.make(profile: profile))
            : StylisedCar.make(profile: profile)
        cars[key] = car
        return car.clone(recursive: true)
    }

    /// Puts the ego car for `quality` in the world, replacing the one there. The world remembers the
    /// quality asked for at once, so a second update doesn't start a second swap while this one loads.
    static func placeCar(in world: Entity, profile: CarProfile, quality: SceneQuality, studio: Entity?) {
        world.components.set(EgoCarComponent(quality: quality))
        Task { @MainActor in
            let car = await car(for: profile, quality: quality)
            guard world.components[EgoCarComponent.self]?.quality == quality else { return }
            world.findEntity(named: egoCarName)?.removeFromParent()
            car.name = egoCarName
            world.addChild(car)
            if let studio { StylisedCar.applyStudioLight(studio, to: car) }
        }
    }

    // MARK: - Update

    static func apply(_ scene: RoadScene, to world: Entity, profile: CarProfile, theme: DriveTheme,
                      quality: SceneQuality = .full) {
        var phone = StylisedCar.phonePosition(profile)
        // Measured while driving: puts the car in the middle of its path.
        if scene.pathOffset != 0 { phone.x = -Float(scene.pathOffset) }
        if let lanes = world.findEntity(named: lanesName) {
            lanes.components.set(LaneScrollComponent(speed: Float(scene.egoSpeed ?? 0)))
        }
        if let path = world.findEntity(named: pathName) {
            updatePath(path, scene: scene, profile: profile, phone: phone, theme: theme)
        }
        if let detected = world.findEntity(named: detectedLanesName) {
            updateDetectedLanes(detected, scene: scene, phone: phone, theme: theme)
        }
        if let markings = world.findEntity(named: markingsName) {
            updateMarkings(markings, scene: scene, phone: phone, theme: theme)
        }
        guard let container = world.findEntity(named: objectsName) else { return }

        var seen = Set<String>()
        for o in quality.visible(scene.objects.filter { $0.cls.isGrounded && $0.distance < Double(far) }) {
            // A track found to be a child gets a new figure (the old one goes with the unseen).
            let name = "obj-\(o.id)\(o.child ? "-child" : "")"
            seen.insert(name)
            let size = o.cls.typicalSize
            let length = Float(min(size.length, 14))
            let target = SIMD3<Float>(phone.x + Float(o.lateral), 0, phone.z - Float(o.distance) - length / 2)
            let key = "\(o.cls.rawValue)|\(o.severity?.rawValue ?? -1)|\(o.coasting)|\(o.isLead)|\(o.braking)|\(String(describing: o.signal))"
            if let e = container.findEntity(named: name), var c = e.components[TrackedObjectComponent.self] {
                c.target = target
                e.components.set(c)
                if c.styleKey != key {
                    style(e, o, theme: theme)
                    c.styleKey = key
                    e.components.set(c)
                }
            } else {
                let e = makeObject(o)
                e.name = name
                e.position = target
                e.components.set(TrackedObjectComponent(target: target, styleKey: key))
                style(e, o, theme: theme)
                container.addChild(e)
            }
            if let e = container.findEntity(named: name) {
                updateRibbon(e, o, path: quality == .full || o.severity != nil ? scene.predictedPath(o) : nil, length: length, theme: theme)
            }
        }
        for child in container.children where !seen.contains(child.name) {
            child.removeFromParent()
        }
    }

    // MARK: - Objects

    /// A simple, readable stand-in for each class: two-box vehicles, tall slabs for people.
    static func makeObject(_ o: RoadScene.Object) -> Entity {
        let root = Entity()
        let s = o.cls.typicalSize
        let w = Float(max(0.4, min(3.0, o.halfWidth * 2)))
        let h = Float(s.height), l = Float(min(s.length, 14))
        switch o.cls {
        case .car:
            let body = ModelEntity(mesh: .generateBox(width: w, height: h * 0.5, depth: l, cornerRadius: 0.18))
            body.position = [0, 0.18 + h * 0.25, 0]
            let cabin = ModelEntity(mesh: .generateBox(width: w * 0.82, height: h * 0.38, depth: l * 0.52,
                                                       cornerRadius: 0.16))
            cabin.position = [0, 0.18 + h * 0.5 + h * 0.17, l * 0.06]
            root.addChild(body)
            root.addChild(cabin)
            addLamps(to: root, width: w, height: 0.18 + h * 0.42, rear: l / 2,
                     centre: [0, 0.18 + h * 0.5 + h * 0.34, l * 0.06 + l * 0.26])
        case .bus, .truck, .train:
            let body = ModelEntity(mesh: .generateBox(width: w, height: h - 0.35, depth: l, cornerRadius: 0.2))
            body.position = [0, 0.35 + (h - 0.35) / 2, 0]
            root.addChild(body)
            addLamps(to: root, width: w, height: 0.8, rear: l / 2, centre: nil)
        case .person:
            for part in person(child: o.child) { root.addChild(part) }
        case .animal:
            for part in animal() { root.addChild(part) }
        default:  // bicycle, motorcycle: a thin vehicle with a rider
            let frame = ModelEntity(mesh: .generateBox(width: 0.25, height: h * 0.45, depth: l, cornerRadius: 0.1))
            frame.position = [0, h * 0.25, 0]
            let rider = ModelEntity(mesh: .generateBox(width: 0.45, height: h * 0.5, depth: 0.4, cornerRadius: 0.18))
            rider.position = [0, h * 0.72, l * 0.1]
            root.addChild(frame)
            root.addChild(rider)
        }
        // Footprint pad: marks the car being followed.
        let pad = ModelEntity(mesh: .generatePlane(width: w + 0.6, depth: l + 0.6, cornerRadius: 0.3))
        pad.name = "pad"
        pad.position = [0, 0.015, 0]
        root.addChild(pad)
        return root
    }

    /// A person: two legs, a body and a head. An adult is 1.75 m with a head of 1/7.5 of that; a
    /// child (about six) 1.15 m with 1/5.5. Facing the camera (the +z side).
    static func person(child: Bool) -> [ModelEntity] {
        let h: Float = child ? 1.15 : 1.75, head = h * (child ? 0.18 : 0.13), w = h * 0.26
        let leg = h * 0.47, body = h - head - leg
        var parts: [ModelEntity] = []
        for x in [-w * 0.22, w * 0.22] {
            let l = ModelEntity(mesh: .generateBox(width: w * 0.3, height: leg, depth: w * 0.36, cornerRadius: w * 0.12))
            l.position = [x, leg / 2, 0]
            parts.append(l)
        }
        let torso = ModelEntity(mesh: .generateBox(width: w, height: body, depth: w * 0.55, cornerRadius: w * 0.25))
        torso.position = [0, leg + body / 2, 0]
        let skull = ModelEntity(mesh: .generateSphere(radius: head * 0.48))
        skull.position = [0, h - head * 0.5, 0]
        return parts + [torso, skull]
    }

    /// A dog-sized animal standing along the road: body, four legs, head towards −z.
    static func animal() -> [ModelEntity] {
        let leg: Float = 0.32, bodyH: Float = 0.26, len: Float = 0.75, w: Float = 0.26
        var parts: [ModelEntity] = []
        for (x, z) in [(-w * 0.32, -len * 0.36), (w * 0.32, -len * 0.36), (-w * 0.32, len * 0.36), (w * 0.32, len * 0.36)] {
            let l = ModelEntity(mesh: .generateBox(width: 0.07, height: leg, depth: 0.07, cornerRadius: 0.03))
            l.position = [x, leg / 2, z]
            parts.append(l)
        }
        let body = ModelEntity(mesh: .generateBox(width: w, height: bodyH, depth: len, cornerRadius: 0.1))
        body.position = [0, leg + bodyH / 2, 0]
        let head = ModelEntity(mesh: .generateBox(width: 0.18, height: 0.18, depth: 0.24, cornerRadius: 0.07))
        head.position = [0, leg + bodyH + 0.06, -len / 2 - 0.06]
        return parts + [body, head]
    }

    static let lampName = "lamp"
    static let glowName = "brake-glow"
    static let blinkLeft = "blink-left"
    static let blinkRight = "blink-right"

    /// Rear lamps facing the camera (the object's +z face): two at the corners and, on cars, the
    /// centre high-mounted one above the rear window.
    static func addLamps(to root: Entity, width w: Float, height y: Float, rear z: Float, centre: SIMD3<Float>?) {
        for side: Float in [-1, 1] {
            let lamp = ModelEntity(mesh: .generateBox(width: 0.32, height: 0.13, depth: 0.04, cornerRadius: 0.03))
            lamp.name = lampName
            lamp.position = [side * (w / 2 - 0.22), y, z + 0.015]
            root.addChild(lamp)
        }
        // Amber indicators at the outer corners, a little higher; `RoadSceneSystem` blinks them.
        // With each, a strip on the road along that side, so the signal reads from far.
        for (side, name) in [(Float(-1), blinkLeft), (1, blinkRight)] {
            let blink = ModelEntity(mesh: .generateBox(width: 0.36, height: 0.2, depth: 0.06, cornerRadius: 0.05))
            blink.name = name
            blink.position = [side * (w / 2 - 0.1), y + 0.2, z + 0.03]
            let strip = ModelEntity(mesh: .generatePlane(width: 0.45, depth: z * 1.6, cornerRadius: 0.2))
            strip.name = name
            strip.position = [side * (w / 2 + 0.4), 0.025, 0]
            for e in [blink, strip] {
                e.isEnabled = false
                root.addChild(e)
            }
        }
        // Red glow on the road behind the car while it brakes, visible from far.
        let glow = ModelEntity(mesh: .generatePlane(width: w + 0.4, depth: 2.2, cornerRadius: 0.9))
        glow.name = glowName
        glow.position = [0, 0.02, z + 1.2]
        root.addChild(glow)
        if let c = centre {
            let bar = ModelEntity(mesh: .generateBox(width: 0.42, height: 0.06, depth: 0.04, cornerRadius: 0.02))
            bar.name = lampName
            bar.position = c
            root.addChild(bar)
        }
    }

    static func style(_ e: Entity, _ o: RoadScene.Object, theme: DriveTheme) {
        let color = PlatformColor(theme.color(for: o))
        let alerted = (o.severity ?? .neutral) >= .caution
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: color)
        m.roughness = 0.35
        m.metallic = 0.15
        m.emissiveColor = .init(color: color)
        m.emissiveIntensity = alerted ? 1.4 : 0.35
        if o.coasting { m.blending = .transparent(opacity: 0.45) }
        for case let model as ModelEntity in e.children
        where !["pad", lampName, glowName, blinkLeft, blinkRight].contains(model.name) {
            model.model?.materials = [m]
        }
        // Brake lamps: bright and unlit (they glow) when the car ahead brakes, else a dim tail red.
        var lamp = UnlitMaterial(color: o.braking ? PlatformColor(red: 1, green: 0.12, blue: 0.1, alpha: 1)
                                                  : PlatformColor(red: 0.35, green: 0.04, blue: 0.04, alpha: 1))
        if o.coasting { lamp.blending = .transparent(opacity: 0.45) }
        for case let model as ModelEntity in e.children where model.name == lampName {
            model.model?.materials = [lamp]
            model.scale = o.braking ? [1.5, 1.9, 1] : [1, 1, 1]
        }
        let amber = UnlitMaterial(color: PlatformColor(red: 1, green: 0.62, blue: 0.08, alpha: 1))
        let left = o.signal == .left || o.signal == .hazard, right = o.signal == .right || o.signal == .hazard
        for case let blink as ModelEntity in e.children where blink.name == blinkLeft || blink.name == blinkRight {
            var m = amber
            if (blink.model?.mesh.bounds.extents.y ?? 0) < 0.01 { m.blending = .transparent(opacity: 0.5) }  // road strip
            blink.model?.materials = [m]
            blink.isEnabled = false
        }
        // The root carries which sides blink; `RoadSceneSystem` shows them in time.
        e.components.set(BlinkComponent(left: left && !o.coasting, right: right && !o.coasting))
        if let glow = e.findEntity(named: glowName) as? ModelEntity {
            var g = UnlitMaterial(color: PlatformColor(red: 1, green: 0.1, blue: 0.08, alpha: 1))
            g.blending = .transparent(opacity: 0.32)
            glow.model?.materials = [g]
            glow.isEnabled = o.braking && !o.coasting
        }
        if let pad = e.findEntity(named: "pad") as? ModelEntity {
            var p = UnlitMaterial(color: color)
            p.blending = .transparent(opacity: .init(floatLiteral: o.isLead || alerted ? 0.4 : 0))
            pad.model?.materials = [p]
            pad.isEnabled = o.isLead || alerted
        }
    }

    // MARK: - Predicted paths (M4)

    static let ribbonName = "ribbon"

    /// A fading arrow on the road from the object towards where it will be (`RoadScene.predictedPath`),
    /// a child of the object so it moves with it. The path is straight (constant speed), so one unit
    /// arrow mesh is shared and only turned and stretched: no meshes are built while driving.
    static func updateRibbon(_ e: Entity, _ o: RoadScene.Object, path: [SIMD2<Double>]?, length _: Float,
                             theme: DriveTheme) {
        let old = e.findEntity(named: ribbonName) as? ModelEntity
        // Scene frame: sideways is +x, forward is −z.
        let end = path?.last.map { SIMD3<Float>(Float($0.y), 0, -Float($0.x)) } ?? .zero
        let reach = simd_length(end)
        guard reach > 0.3, let mesh = unitArrow, let tex = fadeTexture(near: 0.9, far: 0.35) else {
            old?.removeFromParent()
            return
        }
        let ribbon: ModelEntity
        if let old {
            ribbon = old
        } else {
            ribbon = ModelEntity(mesh: mesh)
            ribbon.name = ribbonName
            e.addChild(ribbon)
        }
        let key = "\(o.severity?.rawValue ?? -1)|\(o.cls.rawValue)"
        if ribbon.components[PathKeyComponent.self]?.key != key {
            ribbon.components.set(PathKeyComponent(key: key))
            ribbon.model?.materials = [faded(PlatformColor(theme.color(for: o)), tex)]
        }
        let width: Float = o.cls == .person || o.cls == .animal ? 1.0 : 0.9
        ribbon.transform = Transform(scale: [width, 1, reach], rotation: simd_quatf(from: [0, 0, -1], to: end / reach),
                                     translation: [0, 0.06, 0])  // above the ego path (0.02)
    }

    /// An arrow 1 m wide and 1 m long on the ground, from the origin towards −z: a shaft, then a
    /// head 1.8 wide over the last 30 %. `u` runs along it for the fade.
    static let unitArrow: MeshResource? = {
        var rows: [(SIMD3<Float>, SIMD3<Float>, Float)] = []
        for (z, w) in [(Float(0), Float(0.5)), (0.7, 0.5), (0.7, 0.9), (1, 0.02)] {
            rows.append(([-w, 0, -z], [w, 0, -z], z))
        }
        return strip(rows)
    }()

    // MARK: - Ego path

    static func updatePath(_ path: Entity, scene: RoadScene, profile: CarProfile, phone: SIMD3<Float>,
                           theme: DriveTheme) {
        let start = Float(profile.cameraBehindBumper) + 0.2
        let end = Float(min(scene.lead?.distance ?? 45, 45))
        let key = "\(Int((scene.pathCurvature * 20000).rounded()))|\(Int(scene.pathOffset * 20))|\(Int(end * 2))|\(scene.pathSeverity?.rawValue ?? -1)"
        if path.components[PathKeyComponent.self]?.key == key { return }
        path.components.set(PathKeyComponent(key: key))
        path.children.removeAll()
        guard end > start + 1 else { return }

        let color = PlatformColor(scene.pathSeverity.map { theme.color($0) } ?? theme.accent)
        let hw = Float(scene.pathHalfWidth)
        func rows(from a: Float, to b: Float) -> [(SIMD3<Float>, SIMD3<Float>, Float)] {
            var out: [(SIMD3<Float>, SIMD3<Float>, Float)] = []
            var d = start
            while d <= end + 0.01 {
                let c = phone.x + Float(scene.pathCentre(at: Double(d)))
                out.append(([c + a, 0.02, phone.z - d], [c + b, 0.02, phone.z - d], (d - start) / (end - start)))
                d += 1
            }
            return out
        }
        if let mesh = strip(rows(from: -hw, to: hw)), let tex = fadeTexture(near: 0.38, far: 0.03) {
            path.addChild(ModelEntity(mesh: mesh, materials: [faded(color, tex)]))
        }
        if let tex = fadeTexture(near: 0.95, far: 0.08) {
            for x in [-hw, hw] {
                if let mesh = strip(rows(from: x - 0.06, to: x + 0.06)) {
                    path.addChild(ModelEntity(mesh: mesh, materials: [faded(color, tex)]))
                }
            }
        }
    }

    // MARK: - Detected lanes (M3)

    /// The lane lines the segmenter sees, as glowing strips on the road (rebuilt only when they
    /// move by more than a few centimetres).
    static func updateDetectedLanes(_ root: Entity, scene: RoadScene, phone: SIMD3<Float>, theme: DriveTheme) {
        let key = scene.lanes.map { l in
            "\(Int((l.c0 * 20).rounded())),\(Int((l.c1 * 500).rounded())),\(Int((l.c2 * 20000).rounded())),"
                + "\(Int(l.zMax / 5)),\(l.severity?.rawValue ?? -1)"
        }.joined(separator: "|")
        if root.components[PathKeyComponent.self]?.key == key { return }
        root.components.set(PathKeyComponent(key: key))
        root.children.removeAll()
        guard let tex = fadeTexture(near: 0.9, far: 0.05) else { return }
        for lane in scene.lanes {
            let z0 = Float(max(lane.zMin, 2)), z1 = Float(min(lane.zMax, 60))
            guard z1 > z0 + 2 else { continue }
            let ego = lane.kind != .other
            let hw: Float = lane.severity == nil ? (ego ? 0.09 : 0.06) : 0.16
            var rows: [(SIMD3<Float>, SIMD3<Float>, Float)] = []
            var z = z0
            while z <= z1 + 0.01 {
                let x = phone.x + Float(lane.x(at: Double(z)))
                rows.append(([x - hw, 0.012, phone.z - z], [x + hw, 0.012, phone.z - z], (z - z0) / (z1 - z0)))
                z += 1.5
            }
            let color = lane.severity.map { PlatformColor(theme.color($0)) }
                ?? (ego ? PlatformColor(white: 1, alpha: 1) : PlatformColor(white: 0.85, alpha: 0.6))
            if let mesh = strip(rows) {
                root.addChild(ModelEntity(mesh: mesh, materials: [faded(color, tex)]))
            }
        }
    }

    // MARK: - Crossings and stop lines (M3)

    /// One entity per marking, rebuilt only when its shape or colour changes and otherwise moved
    /// towards the car each frame.
    static func updateMarkings(_ root: Entity, scene: RoadScene, phone: SIMD3<Float>, theme: DriveTheme) {
        var seen = Set<String>()
        for m in scene.markings where m.near < Double(far) && m.near + m.depth > -3 {
            let name = "mark-\(m.id)"
            seen.insert(name)
            let shape = "\(m.kind.rawValue)|\(Int(((m.right - m.left) * 2).rounded()))|\(Int((m.depth * 4).rounded()))|"
                + "\(m.severity?.rawValue ?? -1)"
            var entity = root.findEntity(named: name)
            if entity?.components[PathKeyComponent.self]?.key != shape {
                entity?.removeFromParent()
                let made = makeMarking(m, theme: theme)
                made.name = name
                made.components.set(PathKeyComponent(key: shape))
                root.addChild(made)
                entity = made
            }
            entity?.position = [phone.x + Float((m.left + m.right) / 2), 0.008, phone.z - Float(m.near + m.depth / 2)]
        }
        for child in Array(root.children) where !seen.contains(child.name) { child.removeFromParent() }
    }

    /// A marking centred on its own origin: white bars 50 cm wide every metre (crossing) or one
    /// bar across (stop line).
    static func makeMarking(_ m: RoadScene.Marking, theme: DriveTheme) -> Entity {
        let root = Entity()
        let width = Float(max(0.5, m.right - m.left)), depth = Float(m.depth)
        // Opaque on purpose: RealityKit sorts transparent meshes by entity origin, so the big faded
        // road (origin under the car) would be drawn over transparent bars. Opaque bars draw first
        // and write depth, and sit 8 mm above the road.
        let paint = UnlitMaterial(color: m.severity.map { PlatformColor(theme.color($0)) }
            ?? StylisedCar.color(m.kind == .crossing ? [0.62, 0.63, 0.66] : [0.8, 0.81, 0.84]))
        switch m.kind {
        case .crossing:
            var x = -width / 2 + 0.25
            while x + 0.5 <= width / 2 + 0.01 {
                let bar = ModelEntity(mesh: .generatePlane(width: 0.5, depth: depth, cornerRadius: 0.04), materials: [paint])
                bar.position = [x + 0.25, 0, 0]
                root.addChild(bar)
                x += 1
            }
        case .stopLine:
            root.addChild(ModelEntity(mesh: .generatePlane(width: width, depth: max(0.3, depth), cornerRadius: 0.05),
                                      materials: [paint]))
        }
        return root
    }

    // MARK: - Road

    static func road() -> Entity {
        let root = Entity()
        let rows: [(SIMD3<Float>, SIMD3<Float>, Float)] = stride(from: Float(12), through: -far, by: -6).map { z in
            ([-9, 0, z], [9, 0, z], (12 - z) / (12 + far))
        }
        if let mesh = strip(rows), let tex = fadeTexture(near: 0.95, far: 0) {
            root.addChild(ModelEntity(mesh: mesh, materials: [faded(StylisedCar.color([0.075, 0.085, 0.1]), tex)]))
        }
        return root
    }

    static let dashPeriod: Float = 9

    /// Lane dashes that scroll past at the car's speed.
    static func lanes() -> Entity {
        let root = Entity()
        root.name = lanesName
        for (x, alpha) in [(-5.4, 0.35), (-1.8, 0.8), (1.8, 0.8), (5.4, 0.35)] as [(Float, Float)] {
            var z: Float = 12
            while z > -far {
                let fade = max(0, 1 - (12 - z) / (12 + far))
                var paint = UnlitMaterial(color: StylisedCar.color([0.78, 0.80, 0.84]))
                paint.blending = .transparent(opacity: .init(floatLiteral: alpha * fade))
                let dash = ModelEntity(mesh: .generatePlane(width: 0.12, depth: 3, cornerRadius: 0.05),
                                       materials: [paint])
                dash.position = [x, 0.004, z]
                root.addChild(dash)
                z -= dashPeriod
            }
        }
        root.components.set(LaneScrollComponent(speed: 0))
        return root
    }

    // MARK: - Mesh helpers

    /// A flat strip through pairs of points; `u` (0…1) runs along it for the fade texture.
    static func strip(_ rows: [(SIMD3<Float>, SIMD3<Float>, Float)]) -> MeshResource? {
        guard rows.count > 1 else { return nil }
        var positions: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        for (i, r) in rows.enumerated() {
            positions += [r.0, r.1]
            uvs += [[r.2, 0], [r.2, 1]]
            if i > 0 {
                let a = UInt32(2 * (i - 1))
                indices += [a, a + 2, a + 1, a + 1, a + 2, a + 3]
            }
        }
        var d = MeshDescriptor(name: "strip")
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(Array(repeating: [0, 1, 0], count: positions.count))
        d.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        d.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [d])
    }

    static func faded(_ color: PlatformColor, _ tex: TextureResource) -> UnlitMaterial {
        var m = UnlitMaterial()
        m.color = .init(tint: color, texture: .init(tex))
        m.blending = .transparent(opacity: .init(floatLiteral: 1))
        m.faceCulling = .none
        return m
    }

    private static var textures: [String: TextureResource] = [:]

    /// White texture whose alpha goes from `near` (u = 0) to `far` (u = 1).
    static func fadeTexture(near: Float, far: Float) -> TextureResource? {
        let key = "\(near)-\(far)"
        if let t = textures[key] { return t }
        let w = 256, h = 2
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: cs, colors: [
                  CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(near)),
                  CGColor(srgbRed: 1, green: 1, blue: 1, alpha: CGFloat(far)),
              ] as CFArray, locations: [0, 1]) else { return nil }
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: 0), options: [])
        guard let image = ctx.makeImage(),
              let tex = try? TextureResource(image: image, withName: nil, options: .init(semantic: .color)) else { return nil }
        textures[key] = tex
        return tex
    }
}

// MARK: - Components and systems

/// Where a tracked object should be; `TrackedObjectSystem` eases it there.
/// On the world entity: the quality whose ego car is shown (or being loaded).
struct EgoCarComponent: Component {
    var quality: SceneQuality
}

struct TrackedObjectComponent: Component {
    var target: SIMD3<Float>
    var styleKey: String
}

/// The ego path's current shape, to rebuild its mesh only when it changes.
struct PathKeyComponent: Component {
    var key: String
}

/// A turn-signal lamp: blinks at 1.5 Hz while active.
struct BlinkComponent: Component {
    var left: Bool
    var right: Bool
}

/// Ego speed for scrolling the lane dashes.
struct LaneScrollComponent: Component {
    var speed: Float
}

/// Eases tracked objects towards their latest position (time constant ~0.1 s) and scrolls the
/// lane dashes, every rendered frame.
///
/// RealityKit note: an ECS *system* runs once per rendered frame over all entities that have
/// certain components, which keeps per-frame animation off the SwiftUI update path.
struct RoadSceneSystem: System {
    static let objects = EntityQuery(where: .has(TrackedObjectComponent.self))
    static let lanes = EntityQuery(where: .has(LaneScrollComponent.self))

    init(scene: RealityKit.Scene) {}

    func update(context: SceneUpdateContext) {
        let dt = Float(min(context.deltaTime, 0.1))
        // Indicators blink together, on for the first half of each 0.67 s (1.5 Hz).
        let lit = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1 / 1.5) < 0.5 / 1.5
        let k = 1 - exp(-dt / 0.1)
        for e in context.entities(matching: Self.objects, updatingSystemWhen: .rendering) {
            guard let c = e.components[TrackedObjectComponent.self] else { continue }
            e.position += (c.target - e.position) * k
            if let b = e.components[BlinkComponent.self], b.left || b.right {
                for child in e.children where child.name == RoadSceneBuilder.blinkLeft || child.name == RoadSceneBuilder.blinkRight {
                    let on = lit && (child.name == RoadSceneBuilder.blinkLeft ? b.left : b.right)
                    if child.isEnabled != on { child.isEnabled = on }
                }
            }
        }

        for lanes in context.entities(matching: Self.lanes, updatingSystemWhen: .rendering) {
            guard let speed = lanes.components[LaneScrollComponent.self]?.speed, speed > 0 else { continue }
            // Dashes per line × period: moving one that passes behind the camera to the far end
            // keeps the spacing exact.
            let p = RoadSceneBuilder.dashPeriod
            let wrap = ((12 + RoadSceneBuilder.far) / p).rounded(.up) * p
            for dash in lanes.children {
                var z = dash.position.z + speed * dt
                if z > 12 { z -= wrap }
                dash.position.z = z
            }
        }
    }
}

enum RoadSceneSystems {
    @MainActor private static var registered = false

    @MainActor static func registerOnce() {
        guard !registered else { return }
        TrackedObjectComponent.registerComponent()
        EgoCarComponent.registerComponent()
        PathKeyComponent.registerComponent()
        LaneScrollComponent.registerComponent()
        BlinkComponent.registerComponent()
        RoadSceneSystem.registerSystem()
        registered = true
    }
}

#Preview("Road scene") {
    RoadSceneView(scene: .preview, profile: .cx5)
        .frame(width: 800, height: 450)
        .background(Color.black)
        .environment(\.driveTheme, .night)
}
