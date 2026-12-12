import CoreImage
import DriveCore
import RealityKit
import SwiftUI

/// Builds stylised 3D content from RealityKit primitives (no model files needed).
///
/// Coordinates: metres, y up, the car's forward direction is −z, origin on the ground under the
/// centre of the car.
@MainActor
public enum StylisedCar {
    public static let phoneName = "phone"
    public static let frustumName = "frustum"

    /// Mazda factory colours (approximate linear RGB).
    public enum Paint {
        public static let soulRedCrystal = SIMD3<Float>(0.72, 0.02, 0.045)
        public static let jetBlackMica = SIMD3<Float>(0.018, 0.02, 0.024)
        public static let machineGrey = SIMD3<Float>(0.50, 0.51, 0.53)
        /// Škoda Magic Black (metallic).
        public static let magicBlack = SIMD3<Float>(0.02, 0.02, 0.022)
        /// The Pajero's light, slightly warm metallic silver-grey.
        public static let silverGrey = SIMD3<Float>(0.68, 0.67, 0.63)
    }

    public static let defaultPaint = Paint.soulRedCrystal

    /// The owner's colours: CX-5 Jet Black, CX-60 Machine Grey, MX-5 Soul Red Crystal, Kodiaq black,
    /// Pajero silver-grey.
    public static func paint(for profile: CarProfile) -> SIMD3<Float> {
        switch profile.id {
        case "cx5": Paint.jetBlackMica
        case "cx60": Paint.machineGrey
        case "kodiaq": Paint.magicBlack
        case "pajero": Paint.silverGrey
        default: Paint.soulRedCrystal
        }
    }

    public static func make(profile: CarProfile, paint: SIMD3<Float>? = nil) -> Entity {
        let shape = CarShape.forProfile(profile)
        let car = Entity()
        car.name = "car-\(profile.id)"
        let m = Materials(paint: paint ?? Self.paint(for: profile))
        let L = shape.length

        if let shadow = contactShadow(length: L, width: shape.width) { car.addChild(shadow) }

        // Lower body: bumpers, bonnet, flanks and tailgate, with the wheel arches cut out.
        if let mesh = Loft.mesh(shape: shape, range: 0...1, count: 241, name: "body", section: { t in
            let w = shape.halfWidth(t)
            let bottom = shape.bottomWithArches(t), top = shape.shoulder(t)
            return Section(bottom: bottom, top: top, bottomHalfWidth: w * 0.95, topHalfWidth: w * 0.93,
                           bottomRadius: 0.07, topRadius: 0.13)
        }) {
            car.addChild(ModelEntity(mesh: mesh, materials: [m.paint]))
        }

        // Black cladding along the sills, bumpers and arch edges.
        if shape.cladding > 0, let mesh = Loft.mesh(shape: shape, range: 0.004...0.996, count: 241, name: "cladding",
                                                    section: { t in
            let w = shape.halfWidth(t) + 0.008
            let bottom = shape.bottomWithArches(t) - 0.004
            return Section(bottom: bottom, top: bottom + shape.cladding, bottomHalfWidth: w * 0.95,
                           topHalfWidth: w * 0.955, bottomRadius: 0.06, topRadius: 0.02)
        }) {
            car.addChild(ModelEntity(mesh: mesh, materials: [m.trim]))
        }

        // Glass house: tinted glass with black pillars, as on current Mazdas.
        if let mesh = Loft.mesh(shape: shape, range: shape.cabin, count: 241, name: "glass", section: { t in
            let w = shape.halfWidth(t)
            let base = shape.shoulder(t) - 0.025
            let top = max(base, shape.roof(t))
            return Section(bottom: base, top: top, bottomHalfWidth: w * shape.glassBase,
                           topHalfWidth: w * shape.glassTop, bottomRadius: 0.02, topRadius: 0.14)
        }) {
            car.addChild(ModelEntity(mesh: mesh, materials: [m.glass]))
        }

        // Roof panel in body colour (or a black soft top), sitting on the glass.
        let r = shape.roofPanel
        if let mesh = Loft.mesh(shape: shape, range: r, count: 81, name: "roof", section: { t in
            let u = abs(2 * (t - r.lowerBound) / (r.upperBound - r.lowerBound) - 1)
            let e = pow(max(0, 1 - pow(u, 6)), 1 / 6)
            let w = (shape.halfWidth(t) * shape.glassTop - 0.07) * (0.55 + 0.45 * e)
            let y = shape.roof(t)
            return Section(bottom: y - 0.03, top: y + 0.012, bottomHalfWidth: w, topHalfWidth: w - 0.02,
                           bottomRadius: 0.01, topRadius: 0.03)
        }) {
            car.addChild(ModelEntity(mesh: mesh, materials: [shape.darkRoof ? m.softTop : m.paint]))
        }

        if shape.offroader { addPillars(to: car, shape: shape, m: m) }
        addWheels(to: car, shape: shape, m: m)
        addFront(to: car, shape: shape, m: m)
        addRear(to: car, shape: shape, m: m)
        addMirrors(to: car, shape: shape, m: m)
        return car
    }

    /// All the car's materials.
    @MainActor struct Materials {
        var paint = PhysicallyBasedMaterial()
        var glass = PhysicallyBasedMaterial()
        var trim = PhysicallyBasedMaterial()
        var softTop = PhysicallyBasedMaterial()
        var tyre = PhysicallyBasedMaterial()
        var rimDark = PhysicallyBasedMaterial()
        var rimBright = PhysicallyBasedMaterial()
        var chrome = PhysicallyBasedMaterial()
        var grille = PhysicallyBasedMaterial()
        var lens = PhysicallyBasedMaterial()   // clear light covers (detailed models)
        var brake = PhysicallyBasedMaterial()
        var plate = PhysicallyBasedMaterial()
        var well = UnlitMaterial(color: .black)
        var head = UnlitMaterial(color: StylisedCar.color([0.92, 0.96, 1]))
        var tail = UnlitMaterial(color: StylisedCar.color([0.95, 0.04, 0.06]))

        init(paint rgb: SIMD3<Float>) {
            paint.baseColor = .init(tint: StylisedCar.color(rgb))
            // Dark paints get more metallic flake so their shape still reads on a dark background.
            let isDark = rgb.x + rgb.y + rgb.z < 0.3
            paint.metallic = .init(floatLiteral: isDark ? 0.75 : 0.35)
            paint.roughness = .init(floatLiteral: isDark ? 0.32 : 0.28)
            paint.clearcoat = .init(floatLiteral: 1)
            paint.clearcoatRoughness = .init(floatLiteral: 0.03)

            glass.baseColor = .init(tint: StylisedCar.color([0.015, 0.018, 0.022]))
            glass.metallic = 0.2
            glass.roughness = 0.12
            glass.clearcoat = .init(floatLiteral: 1)
            glass.clearcoatRoughness = .init(floatLiteral: 0.02)

            trim.baseColor = .init(tint: StylisedCar.color([0.035, 0.037, 0.04]))
            trim.roughness = 0.65
            softTop.baseColor = .init(tint: StylisedCar.color([0.03, 0.03, 0.032]))
            softTop.roughness = 0.9
            tyre.baseColor = .init(tint: StylisedCar.color([0.025, 0.025, 0.028]))
            tyre.roughness = 0.9
            rimDark.baseColor = .init(tint: StylisedCar.color([0.05, 0.052, 0.056]))
            rimDark.metallic = 0.6
            rimDark.roughness = 0.45
            rimBright.baseColor = .init(tint: StylisedCar.color([0.72, 0.74, 0.77]))
            rimBright.metallic = 1.0
            rimBright.roughness = 0.18
            chrome.baseColor = .init(tint: StylisedCar.color([0.85, 0.86, 0.88]))
            chrome.metallic = 1.0
            chrome.roughness = 0.08
            grille.baseColor = .init(tint: StylisedCar.color([0.01, 0.011, 0.013]))
            grille.metallic = 0.3
            grille.roughness = 0.15
            grille.clearcoat = .init(floatLiteral: 1)
            lens.baseColor = .init(tint: StylisedCar.color([0.9, 0.92, 0.95]))
            lens.roughness = 0.02
            lens.clearcoat = .init(floatLiteral: 1)
            lens.blending = .transparent(opacity: .init(floatLiteral: 0.18))
            brake.baseColor = .init(tint: StylisedCar.color([0.22, 0.22, 0.23]))
            brake.metallic = 0.9
            brake.roughness = 0.4
            plate.baseColor = .init(tint: StylisedCar.color([0.75, 0.76, 0.78]))
            plate.roughness = 0.6
            for i in [\Materials.paint, \.glass, \.trim, \.softTop, \.tyre, \.rimDark, \.rimBright, \.chrome, \.grille,
                      \.lens, \.brake, \.plate] {
                self[keyPath: i].faceCulling = .none
            }
        }
    }

    /// Body-colour B, C and D pillars between the side windows (the off-roader's glass is not one
    /// black band). Positions from a side photo of the Pajero, as `t` ranges along the car.
    static func addPillars(to car: Entity, shape: CarShape, m: Materials) {
        for (t0, t1) in [(0.545, 0.565), (0.738, 0.752), (0.925, 0.968)] as [(Float, Float)] {
            let t = (t0 + t1) / 2
            let base = shape.shoulder(t) - 0.02, top = shape.roof(t) - 0.02
            let w = shape.halfWidth(t)
            let xb = w * shape.glassBase, xt = w * shape.glassTop
            let tilt = atan2(xb - xt, top - base)
            let depth = max(0.05, shape.z(t1) - shape.z(t0))
            for side in [-1, 1] as [Float] {
                let pillar = ModelEntity(mesh: .generateBox(width: 0.03, height: top - base, depth: depth, cornerRadius: 0.01),
                                         materials: [m.paint])
                pillar.position = [side * ((xb + xt) / 2 + 0.008), (base + top) / 2, shape.z(t)]
                // Lean in with the glass: a z-rotation by −side·tilt tips the top towards the centre.
                pillar.orientation = simd_quatf(angle: side * tilt, axis: [0, 0, 1])
                car.addChild(pillar)
            }
        }
    }

    /// Tyres, ten-spoke two-tone rims, and dark wheel wells so the arches don't look hollow.
    static func addWheels(to car: Entity, shape: CarShape, m: Materials) {
        let R = shape.wheelRadius, tw = shape.wheelWidth
        for i in shape.axles.indices {
            let z = shape.axleZ(i)
            let well = ModelEntity(mesh: .generateBox(width: shape.track - tw - 0.02, height: R * 1.1,
                                                      depth: shape.archRadius * 1.7, cornerRadius: 0.05),
                                   materials: [m.well])
            well.position = [0, R + R * 0.45, z]
            car.addChild(well)
            for side in [-1, 1] as [Float] {
                let wheel = Entity()
                wheel.position = [side * (shape.track / 2), R, z]
                // Cylinder axis is y; turn it to x. Local +y then points to world −x.
                wheel.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
                car.addChild(wheel)
                let out: Float = side > 0 ? -1 : 1  // local y of the outer face
                wheel.addChild(ModelEntity(mesh: .generateCylinder(height: tw, radius: R), materials: [m.tyre]))
                let sidewall = ModelEntity(mesh: .generateCylinder(height: 0.01, radius: R * 0.93), materials: [m.trim])
                sidewall.position = [0, out * (tw / 2), 0]
                wheel.addChild(sidewall)
                let rimR = R * 0.68
                let barrel = ModelEntity(mesh: .generateCylinder(height: 0.012, radius: rimR), materials: [m.rimDark])
                barrel.position = [0, out * (tw / 2 + 0.006), 0]
                wheel.addChild(barrel)
                let lip = ModelEntity(mesh: .generateCylinder(height: 0.014, radius: rimR + 0.012), materials: [m.rimBright])
                lip.position = [0, out * (tw / 2 + 0.002), 0]
                wheel.addChild(lip)
                for k in 0..<10 {
                    let pivot = Entity()
                    pivot.orientation = simd_quatf(angle: Float(k) * .pi / 5, axis: [0, 1, 0])
                    let len = rimR - 0.05
                    let spoke = ModelEntity(mesh: .generateBox(width: 0.034, height: 0.014, depth: len, cornerRadius: 0.006),
                                            materials: [m.rimBright])
                    spoke.position = [0, out * (tw / 2 + 0.016), len / 2 + 0.035]
                    pivot.addChild(spoke)
                    wheel.addChild(pivot)
                }
                let cap = ModelEntity(mesh: .generateCylinder(height: 0.02, radius: 0.055), materials: [m.rimDark])
                cap.position = [0, out * (tw / 2 + 0.02), 0]
                wheel.addChild(cap)
            }
        }
    }

    /// Grille, chrome "wing" and slim LED headlights following the curve of the nose.
    static func addFront(to car: Entity, shape: CarShape, m: Materials) {
        let L = shape.length
        let gw = shape.grilleWidth, gh = shape.grilleHeight
        let grille = ModelEntity(mesh: .generateBox(width: gw, height: gh, depth: 0.04, cornerRadius: min(0.06, gh * 0.4)),
                                 materials: [m.grille])
        // Just proud of the nose at the centre line; the nose curves back towards the corners.
        grille.position = [0, shape.grilleY, -L / 2 + 0.008]
        car.addChild(grille)
        if shape.offroader {
            // Horizontal slats, and the intercooler scoop on the bonnet (just left of centre).
            for k in 0..<3 {
                let slat = ModelEntity(mesh: .generateBox(width: gw * 0.94, height: 0.022, depth: 0.03, cornerRadius: 0.008),
                                       materials: [m.trim])
                slat.position = [0, shape.grilleY + (Float(k) - 1) * gh * 0.3, grille.position.z - 0.012]
                car.addChild(slat)
            }
            let t: Float = 0.16
            let scoop = ModelEntity(mesh: .generateBox(width: 0.34, height: 0.07, depth: 0.30, cornerRadius: 0.03),
                                    materials: [m.paint])
            scoop.position = [-0.15, shape.shoulder(t) + 0.02, shape.z(t)]
            car.addChild(scoop)
            let mouth = ModelEntity(mesh: .generateBox(width: 0.24, height: 0.035, depth: 0.02, cornerRadius: 0.01),
                                    materials: [m.well])
            mouth.position = [-0.15, shape.shoulder(t) + 0.03, shape.z(t) - 0.15]
            car.addChild(mouth)
        } else {
            let wing = ModelEntity(mesh: .generateBox(width: gw * 0.96, height: 0.018, depth: 0.03, cornerRadius: 0.008),
                                   materials: [m.chrome])
            wing.position = [0, shape.grilleY - gh / 2 + 0.03, grille.position.z - 0.025]
            car.addChild(wing)
        }
        addLightStrips(to: car, shape: shape, y: shape.headlightY, front: true, material: m.head, frame: m.grille)
    }

    static func addRear(to car: Entity, shape: CarShape, m: Materials) {
        addLightStrips(to: car, shape: shape, y: shape.taillightY, front: false, material: m.tail, frame: m.grille)
        guard shape.offroader else { return }
        // Spare wheel on the tailgate, right of centre, in a dark cover with a light rim band.
        let R = shape.wheelRadius * 0.98
        let spare = Entity()
        spare.position = [0.26, shape.taillightY + 0.02, shape.length / 2 + shape.wheelWidth / 2 + 0.03]
        spare.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])  // cylinder axis y → z
        car.addChild(spare)
        spare.addChild(ModelEntity(mesh: .generateCylinder(height: shape.wheelWidth, radius: R), materials: [m.plate]))
        let face = ModelEntity(mesh: .generateCylinder(height: 0.01, radius: R * 0.8), materials: [m.trim])
        face.position = [0, -(shape.wheelWidth / 2 + 0.002), 0]  // local −y is world +z (backwards)
        spare.addChild(face)
    }

    /// A pair of thin light bars set into the body surface at height `y`.
    static func addLightStrips(to car: Entity, shape: CarShape, y: Float, front: Bool,
                               material: UnlitMaterial, frame: PhysicallyBasedMaterial) {
        let half = shape.width / 2
        let span = front ? shape.lamp.front : shape.lamp.rear
        let x0 = half * span.0, x1 = half * span.1
        let litH = front ? shape.lamp.lit : (shape.lamp.rearLit ?? shape.lamp.lit)
        let boxH = front ? shape.lamp.housing : (shape.lamp.rearHousing ?? shape.lamp.housing)
        let t0 = shape.frontT(atHalfWidth: x0), t1 = shape.frontT(atHalfWidth: x1)
        // A square body has flat ends: lamps sit flat on them instead of following the corner round.
        let dz = shape.offroader ? 0 : shape.z(t1) - shape.z(t0)  // > 0: the outer end sits further back
        let len = ((x1 - x0) * (x1 - x0) + dz * dz).squareRoot()
        let angle = atan2(dz, x1 - x0)
        let zc = shape.offroader ? shape.z(t0) - 0.012 : (shape.z(t0) + shape.z(t1)) / 2 - 0.004
        for side in [-1, 1] as [Float] {
            let housing = ModelEntity(mesh: .generateBox(width: len + 0.04, height: boxH, depth: 0.03, cornerRadius: 0.02),
                                      materials: [frame])
            let strip = ModelEntity(mesh: .generateBox(width: len, height: litH, depth: 0.03,
                                                       cornerRadius: min(0.012, litH * 0.4)),
                                    materials: [material])
            strip.position = [0, boxH > 0.1 ? 0 : 0.012, front ? -0.006 : 0.006]
            housing.addChild(strip)
            // Rotate about y so the bar follows the nose (or tail) as it curves back.
            // A y-rotation by θ maps +x to (cos θ, 0, −sin θ).
            housing.orientation = simd_quatf(angle: side * angle * (front ? -1 : 1), axis: [0, 1, 0])
            housing.position = [side * (x0 + x1) / 2, y, front ? zc : -zc]
            car.addChild(housing)
        }
    }

    static func addMirrors(to car: Entity, shape: CarShape, m: Materials) {
        let t = shape.cabin.lowerBound + 0.045
        let w = shape.halfWidth(t) * shape.glassBase
        let y = shape.shoulder(t) + 0.09
        for side in [-1, 1] as [Float] {
            let arm = ModelEntity(mesh: .generateBox(width: 0.1, height: 0.04, depth: 0.08, cornerRadius: 0.015),
                                  materials: [m.trim])
            arm.position = [side * (w + 0.04), y - 0.02, shape.z(t) + 0.08]
            car.addChild(arm)
            let head = ModelEntity(mesh: .generateBox(width: 0.2, height: 0.12, depth: 0.11, cornerRadius: 0.045),
                                   materials: [m.paint])
            head.position = [side * (w + 0.15), y + 0.02, shape.z(t) + 0.1]
            if shape.darkRoof {  // smaller mirrors on the roadster
                head.scale = [0.7, 0.7, 0.7]
                head.position.x = side * (w + 0.11)
            }
            car.addChild(head)
        }
    }

    /// Soft "photo studio" lighting: a dark room with large softboxes, used for reflections on the
    /// paint and glass (image-based lighting). Apply with `applyStudioLight(to:)`.
    public static func studioLight() -> Entity? {
        let w = 1024, h = 512
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Row 0 of the context is the bottom of the image (= below the car).
        let sky = CGGradient(colorsSpace: cs, colors: [
            CGColor(srgbRed: 0.02, green: 0.025, blue: 0.03, alpha: 1),   // floor
            CGColor(srgbRed: 0.10, green: 0.12, blue: 0.13, alpha: 1),    // horizon
            CGColor(srgbRed: 0.18, green: 0.22, blue: 0.24, alpha: 1),    // ceiling
        ] as CFArray, locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        // Softboxes: a long one overhead and tall ones around, which draw the highlight lines.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: Double(h) * 0.86, width: Double(w), height: Double(h) * 0.06))
        for (x, bw) in [(0.08, 0.05), (0.33, 0.04), (0.58, 0.06), (0.83, 0.035)] as [(Double, Double)] {
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.97, blue: 1, alpha: 0.85))
            ctx.fill(CGRect(x: Double(w) * x, y: Double(h) * 0.52, width: Double(w) * bw, height: Double(h) * 0.24))
        }
        ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.85, blue: 0.75, alpha: 0.35))  // faint teal bounce
        ctx.fill(CGRect(x: Double(w) * 0.45, y: Double(h) * 0.47, width: Double(w) * 0.3, height: Double(h) * 0.04))
        // Soft edges on the softboxes, so reflections stay smooth on curved panels.
        guard let sharp = ctx.makeImage(), let image = blurred(sharp, radius: 10),
              let env = try? EnvironmentResource(equirectangular: image, options: .init()) else { return nil }
        let light = Entity()
        light.name = "studio-light"
        light.components.set(ImageBasedLightComponent(source: .single(env), intensityExponent: 1.3))
        return light
    }

    static func blurred(_ image: CGImage, radius: Double) -> CGImage? {
        let input = CIImage(cgImage: image).clampedToExtent()
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return image }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let out = filter.outputImage else { return image }
        return CIContext().createCGImage(out, from: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// Makes every model under `root` receive the studio reflections.
    public static func applyStudioLight(_ light: Entity, to root: Entity) {
        if root.components.has(ModelComponent.self) {
            root.components.set(ImageBasedLightReceiverComponent(imageBasedLight: light))
        }
        for child in root.children { applyStudioLight(light, to: child) }
    }

    /// The phone on the windshield plus a translucent cone showing where the camera looks.
    /// Position: `cameraBehindBumper` from the front, `cameraHeight` above the road, slightly right of
    /// centre (behind the rear-view mirror).
    public static func phone(profile: CarProfile, pitch: Double, accent: SIMD3<Float>) -> Entity {
        let root = Entity()
        root.name = phoneName
        root.position = phonePosition(profile)

        let phone = ModelEntity(mesh: .generateBox(width: 0.165, height: 0.078, depth: 0.012, cornerRadius: 0.01),
                                materials: [UnlitMaterial(color: color(accent))])
        root.addChild(phone)

        // Cone: generated along +y with the tip at +height/2; turn it to open towards −z.
        let length: Float = 1.8
        var coneMat = UnlitMaterial(color: color(accent))
        coneMat.blending = .transparent(opacity: .init(floatLiteral: 0.2))
        let cone = ModelEntity(mesh: .generateCone(height: length, radius: 0.62), materials: [coneMat])
        cone.name = frustumName
        cone.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        cone.position = [0, 0, -length / 2]
        let pivot = Entity()
        pivot.name = "\(frustumName)-pivot"
        pivot.addChild(cone)
        root.addChild(pivot)
        setPitch(pitch, on: root)
        return root
    }

    public static func phonePosition(_ profile: CarProfile) -> SIMD3<Float> {
        [0.12, Float(profile.cameraHeight), -Float(profile.length) / 2 + Float(profile.cameraBehindBumper)]
    }

    /// Tilts the view cone down by `pitch` radians.
    public static func setPitch(_ pitch: Double, on phone: Entity) {
        phone.findEntity(named: "\(frustumName)-pivot")?.orientation =
            simd_quatf(angle: -Float(pitch), axis: [1, 0, 0])
    }

    /// Round patch of road that fades into the background, with lane dashes that fade too.
    public static func ground(radius: Float = 6.5) -> Entity {
        let root = Entity()
        if let tex = radialTexture(rgb: [0.085, 0.095, 0.11], innerAlpha: 0.9, outerAlpha: 0, falloffStart: 0.1) {
            var mat = UnlitMaterial()
            mat.color = .init(tint: .white, texture: .init(tex))
            mat.blending = .transparent(opacity: .init(floatLiteral: 1))
            let disc = ModelEntity(mesh: .generatePlane(width: radius * 2, depth: radius * 2), materials: [mat])
            root.addChild(disc)
        }
        for x in [-1.8, 1.8] as [Float] {
            var z: Float = -radius
            while z < radius {
                let fade = max(0, 1 - abs(z + 1.5) / radius)
                var paint = UnlitMaterial(color: color([0.78, 0.80, 0.84]))
                paint.blending = .transparent(opacity: .init(floatLiteral: fade * 0.9))
                let dash = ModelEntity(mesh: .generatePlane(width: 0.12, depth: 3, cornerRadius: 0.05),
                                       materials: [paint])
                dash.position = [x, 0.003, z + 1.5]
                root.addChild(dash)
                z += 7
            }
        }
        return root
    }

    /// Soft dark ellipse under the car ("contact shadow"), cheaper and softer than real shadows.
    static func contactShadow(length: Float, width: Float) -> Entity? {
        guard let tex = radialTexture(rgb: [0, 0, 0], innerAlpha: 0.75, outerAlpha: 0, falloffStart: 0.45) else {
            return nil
        }
        var mat = UnlitMaterial()
        mat.color = .init(tint: .white, texture: .init(tex))
        mat.blending = .transparent(opacity: .init(floatLiteral: 1))
        let e = ModelEntity(mesh: .generatePlane(width: width * 1.35, depth: length * 1.2), materials: [mat])
        e.position = [0, 0.006, 0]
        return e
    }

    /// Square texture: colour `rgb`, alpha going from `innerAlpha` (centre) to `outerAlpha` (edge).
    static func radialTexture(rgb: SIMD3<Float>, innerAlpha: Float, outerAlpha: Float,
                              falloffStart: Float, size: Int = 256) -> TextureResource? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let inner = CGColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: CGFloat(innerAlpha))
        let outer = CGColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: CGFloat(outerAlpha))
        guard let gradient = CGGradient(colorsSpace: cs, colors: [inner, inner, outer] as CFArray,
                                        locations: [0, CGFloat(falloffStart), 1]) else { return nil }
        let c = CGPoint(x: size / 2, y: size / 2)
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(size) / 2,
                               options: [])
        guard let image = ctx.makeImage() else { return nil }
        return try? TextureResource(image: image, withName: nil, options: .init(semantic: .color))
    }

    static func color(_ rgb: SIMD3<Float>) -> PlatformColor {
        PlatformColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
    }
}

#if os(iOS)
public typealias PlatformColor = UIColor
#else
public typealias PlatformColor = NSColor
#endif
