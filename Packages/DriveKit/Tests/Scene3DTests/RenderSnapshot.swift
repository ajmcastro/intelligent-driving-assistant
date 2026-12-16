import DriveCore
import DriveUI
import Foundation
import ImageIO
import Metal
import RealityKit
import Testing

@testable import Scene3D

/// Renders the 3D road scene to PNGs offscreen, for looking at it without the app. Runs only when
/// `IDA_RENDER_DIR` is set: `IDA_RENDER_DIR=/tmp/x swift test --filter RenderSnapshot`.
@MainActor
struct RenderSnapshot {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IDA_RENDER_DIR"] != nil))
    func crossingAndCutIn() async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["IDA_RENDER_DIR"]!)
        let profile = CarProfile.cx5
        let scene = RoadScene(objects: [
            // Crossing from the right kerb at 1.4 m/s, an alert about them.
            .init(id: 1, cls: .person, distance: 16, lateral: 2.6, halfWidth: 0.3, rangeRate: -11.1,
                  severity: .warning, lateralRate: -1.4),
            // Standing on the pavement, a child beside them: no arrows.
            .init(id: 2, cls: .person, distance: 22, lateral: -5, halfWidth: 0.3, rangeRate: -11.1, lateralRate: 0.1),
            .init(id: 5, cls: .person, distance: 22, lateral: -4.3, halfWidth: 0.2, rangeRate: -11.1, lateralRate: 0.1,
                  child: true),
            // A car in the left lane moving into ours.
            .init(id: 3, cls: .car, distance: 11, lateral: -2.8, halfWidth: 0.9, rangeRate: 0, severity: .caution,
                  lateralRate: 1.2),
            // A dog trotting in from the right verge.
            .init(id: 4, cls: .animal, distance: 9, lateral: 4.5, halfWidth: 0.4, rangeRate: -11.1, lateralRate: -2),
        ], egoSpeed: 11.1, cameraHeight: profile.cameraHeight, pitch: 0.03).with {
            $0.markings = [.init(id: 1, kind: .crossing, near: 17, far: 21, left: -5, right: 3.5)]
        }
        RoadSceneSystems.registerOnce()
        // road-scene.png at full quality, road-scene-reduced.png as a warm device draws it.
        for quality in [SceneQuality.full, .reduced] {
        let world = Entity()
        world.name = RoadSceneBuilder.worldName
        world.addChild(RoadSceneBuilder.road())
        world.addChild(RoadSceneBuilder.lanes())
        for name in [RoadSceneBuilder.objectsName, RoadSceneBuilder.pathName, RoadSceneBuilder.detectedLanesName,
                     RoadSceneBuilder.markingsName] {
            let e = Entity()
            e.name = name
            world.addChild(e)
        }
        world.addChild(await RoadSceneBuilder.car(for: profile, quality: quality))
        RoadSceneBuilder.apply(scene, to: world, profile: profile, theme: .night, quality: quality)

        let sun = DirectionalLight()
        sun.light.intensity = 2400
        sun.look(at: .zero, from: [3, 7, 5], relativeTo: nil)
        let camera = PerspectiveCamera()
        RoadSceneBuilder.frame(camera, compact: false, profile: profile)

        let renderer = try RealityRenderer()
        renderer.entities.append(contentsOf: [world, sun, camera])
        renderer.activeCamera = camera
        let device = try #require(MTLCreateSystemDefaultDevice())
        let (w, h) = (1280, 720)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        let tex = try #require(device.makeTexture(descriptor: desc))
        for _ in 0..<3 {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1 / 30, cameraOutput: .init(.singleProjection(colorTexture: tex)),
                                                 onComplete: { _ in done.resume() })
                } catch { done.resume() }
            }
        }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let ctx = try #require(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        let image = try #require(ctx.makeImage())
        let url = dir.appendingPathComponent(quality == .full ? "road-scene.png" : "road-scene-reduced.png") as CFURL
        let dest = try #require(CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        }
    }
}
