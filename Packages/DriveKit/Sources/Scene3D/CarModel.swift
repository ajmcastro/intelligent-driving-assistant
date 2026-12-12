import DriveCore
import Foundation
import RealityKit

/// A detailed car model bought for a profile, converted by `tools/blender/export_car.py` into
/// `car-<profile id>.usdz` in the app bundle. The file holds one entity per *role* (paint, glass,
/// tyre, ...); the materials in the file are ignored and each role gets ours, so the paint colour is
/// chosen here. Without a file, callers fall back to `StylisedCar`.
public enum CarModel {
    /// Roles written by the export script, and the material each one gets.
    enum Role: String, CaseIterable {
        case paint, trim, glass, lens, chrome, rim, tyre, brake, plate, interior
        /// Grilles and air intakes seen as holes: plain black, unshaded (shaded black mesh reads as
        /// grey under the studio light).
        case opening
        case glossBlack = "gloss_black", headLight = "head_light", tailLight = "tail_light"
    }

    /// Loaded files, so switching cars or screens doesn't parse a 50–80 MB file again.
    @MainActor private static var cache: [String: Entity] = [:]

    /// Whether a model file exists for this profile.
    public static func isAvailable(for profile: CarProfile, in bundle: Bundle = .main) -> Bool {
        url(for: profile, in: bundle) != nil
    }

    static func url(for profile: CarProfile, in bundle: Bundle) -> URL? {
        bundle.url(forResource: "car-\(profile.id)", withExtension: "usdz")
    }

    /// The car in Scene3D's frame: metres, y up, nose towards −z, centred, wheels on y = 0, scaled
    /// to the profile's length (so the phone sits where `StylisedCar.phonePosition` puts it).
    /// `nil` if there is no file or it can't be read.
    @MainActor
    public static func load(profile: CarProfile, paint: SIMD3<Float>? = nil, bundle: Bundle = .main) async -> Entity? {
        let source: Entity
        if let cached = cache[profile.id] {
            source = cached
        } else {
            guard let url = url(for: profile, in: bundle),
                  let loaded = try? await Entity(contentsOf: url) else { return nil }
            cache[profile.id] = loaded
            source = loaded
        }
        let model = source.clone(recursive: true)

        let m = StylisedCar.Materials(paint: paint ?? StylisedCar.paint(for: profile))
        applyMaterials(to: model, role: nil, m: m)

        // Fit: the file is already in metres, but trust the profile for length and placement.
        let fit = Entity()
        fit.addChild(model)
        let b = model.visualBounds(relativeTo: fit)
        let length = b.max.z - b.min.z
        if length > 0.1 {
            let s = Float(profile.length) / length
            model.scale = [s, s, s]
            model.position = [-b.center.x * s, -b.min.y * s, -b.center.z * s]
        }

        let car = Entity()
        car.name = "car-\(profile.id)"
        let width = (b.max.x - b.min.x) * model.scale.x
        if let shadow = StylisedCar.contactShadow(length: Float(profile.length), width: width * 0.9) {
            car.addChild(shadow)
        }
        car.addChild(fit)
        return car
    }

    /// Gives every mesh the material of its role, found from its own or a parent's name.
    @MainActor
    static func applyMaterials(to entity: Entity, role inherited: Role?, m: StylisedCar.Materials) {
        let role = Role(rawValue: entity.name) ?? inherited
        if var model = entity.components[ModelComponent.self] {
            let material = role.map { m.material(for: $0) } ?? m.trim
            model.materials = Array(repeating: material, count: max(1, model.materials.count))
            entity.components.set(model)
        }
        for child in entity.children { applyMaterials(to: child, role: role, m: m) }
    }
}

extension StylisedCar.Materials {
    /// Material for a role of a `CarModel`.
    func material(for role: CarModel.Role) -> any Material {
        switch role {
        case .paint: paint
        case .trim, .interior: trim
        case .glossBlack: grille
        case .glass: glass
        case .lens: lens
        case .chrome: chrome
        case .rim: rimDark
        case .tyre: tyre
        case .brake: brake
        case .plate: plate
        case .headLight: head
        case .tailLight: tail
        case .opening: well
        }
    }
}
