import DriveCore
import RealityKit
import SwiftUI

/// 3D view of the car on a road, optionally with the phone and its view cone.
/// Drag to orbit. Used as the home-screen hero and in the calibration screen.
public struct CarSceneView: View {
    /// Where the virtual camera looks from.
    public enum Viewpoint: Sendable {
        /// Three-quarter front view, for the home screen.
        case hero
        /// Side view, so the phone's view cone and tilt are easy to read (calibration).
        case side
    }

    var profile: CarProfile
    var viewpoint: Viewpoint
    var pitch: Double
    var showPhone: Bool
    var autoRotate: Bool
    var interactive: Bool
    var accent: SIMD3<Float>

    /// - Parameter interactive: drag to orbit around the car (otherwise a fixed, framed camera).
    public init(profile: CarProfile, viewpoint: Viewpoint = .hero, pitch: Double = 0, showPhone: Bool = true,
                autoRotate: Bool = false, interactive: Bool = false, accent: SIMD3<Float> = [0.2, 0.84, 0.74]) {
        self.profile = profile
        self.viewpoint = viewpoint
        self.pitch = pitch
        self.showPhone = showPhone
        self.autoRotate = autoRotate
        self.interactive = interactive
        self.accent = accent
    }

    public var body: some View {
        RealityView { content in
            TurntableSystem.registerOnce()
            content.camera = .virtual
            let world = Entity()
            world.name = "world"
            world.addChild(StylisedCar.ground())
            // The bought, detailed model when its file is in the app; otherwise the built one.
            let car = await CarModel.load(profile: profile) ?? StylisedCar.make(profile: profile)
            world.addChild(car)
            if showPhone {
                world.addChild(StylisedCar.phone(profile: profile, pitch: pitch, accent: accent))
            }
            if autoRotate {
                world.components.set(TurntableComponent(speed: 0.18))
            }

            let sun = DirectionalLight()
            sun.light.intensity = 2600
            sun.look(at: .zero, from: [3, 6, 4], relativeTo: nil)
            let fill = DirectionalLight()
            fill.light.intensity = 1400
            fill.light.color = .init(red: 0.6, green: 0.75, blue: 1, alpha: 1)
            fill.look(at: .zero, from: [-5, 3, -4], relativeTo: nil)

            let camera = PerspectiveCamera()
            camera.camera.fieldOfViewInDegrees = 30
            switch viewpoint {
            case .hero:
                camera.look(at: [0, Float(profile.height) * 0.4, 0], from: [-6.6, 3.0, -8.6], relativeTo: nil)
            case .side:
                camera.camera.fieldOfViewInDegrees = 34
                camera.look(at: [0, Float(profile.height) * 0.5, -0.2], from: [13.5, 3.4, -1.0], relativeTo: nil)
            }

            if let studio = StylisedCar.studioLight() {
                content.add(studio)
                StylisedCar.applyStudioLight(studio, to: world)
            }
            content.add(world)
            content.add(sun)
            content.add(fill)
            content.add(camera)
            if interactive { content.cameraTarget = car }
        } update: { content in
            guard let world = content.entities.first(where: { $0.name == "world" }) else { return }
            if let phone = world.findEntity(named: StylisedCar.phoneName) {
                phone.position = StylisedCar.phonePosition(profile)
                StylisedCar.setPitch(pitch, on: phone)
            }
        }
        .realityViewCameraControls(interactive ? .orbit : .none)
    }
}

/// Slowly rotates an entity around the vertical axis.
public struct TurntableComponent: Component {
    public var speed: Float  // radians per second
    public init(speed: Float) { self.speed = speed }
}

public struct TurntableSystem: System {
    static let query = EntityQuery(where: .has(TurntableComponent.self))

    public init(scene: RealityKit.Scene) {}

    public func update(context: SceneUpdateContext) {
        for entity in context.entities(matching: Self.query, updatingSystemWhen: .rendering) {
            guard let t = entity.components[TurntableComponent.self] else { continue }
            entity.orientation *= simd_quatf(angle: t.speed * Float(context.deltaTime), axis: [0, 1, 0])
        }
    }

    @MainActor private static var registered = false

    @MainActor public static func registerOnce() {
        guard !registered else { return }
        TurntableComponent.registerComponent()
        TurntableSystem.registerSystem()
        registered = true
    }
}

#Preview("Car scene — CX-5") {
    CarSceneView(profile: .cx5, pitch: 0.05, autoRotate: true)
        .frame(width: 700, height: 420)
        .background(Color.black)
}
