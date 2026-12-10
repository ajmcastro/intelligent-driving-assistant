import Foundation

/// Camera and road geometry. See docs/03-architecture.md §3.5.
///
/// Conventions
/// - The phone is mounted in landscape with its top edge to the LEFT (USB-C port on the right when
///   looking at the screen). In this orientation the back camera's buffers are unrotated
///   ("landscapeSensor"), so image x → right, image y → down.
/// - Camera frame: x right, y down, z forward (into the scene).
/// - Device frame (Core Motion): x right edge, y top edge, z out of the screen (portrait).
///   With the mount orientation above: camera x = −device y, camera y = −device x,
///   camera z = −device z.
/// - Pitch > 0: camera looks down. Roll > 0: the horizon tilts clockwise in the image.
public enum Geometry {
    /// Gravity (from Core Motion, device frame) expressed in the camera frame.
    public static func gravityInCamera(deviceGravity g: Vector3) -> Vector3 {
        Vector3(-g.y, -g.x, -g.z).normalized
    }

    /// Camera pitch in radians from device gravity (positive = looking down).
    public static func pitch(deviceGravity g: Vector3) -> Double {
        let c = gravityInCamera(deviceGravity: g)
        return asin(max(-1, min(1, c.z)))
    }

    /// Camera roll in radians from device gravity (0 when the image's down direction is vertical).
    public static func roll(deviceGravity g: Vector3) -> Double {
        let c = gravityInCamera(deviceGravity: g)
        return atan2(c.x, c.y)
    }

    /// Image row of the horizon at the image centre column, for a camera with `pitch` (rad).
    public static func horizonRow(pitch: Double, intrinsics k: CameraIntrinsics) -> Double {
        k.cy - k.fy * tan(pitch)
    }

    /// Forward distance (m) to a point on a flat road seen at image row `y`.
    /// Returns nil at or above the horizon.
    public static func groundDistance(imageRow y: Double, cameraHeight h: Double, pitch: Double,
                                      intrinsics k: CameraIntrinsics) -> Double? {
        let angleBelowHorizon = pitch + atan((y - k.cy) / k.fy)
        guard angleBelowHorizon > 1e-4 else { return nil }
        return h / tan(angleBelowHorizon)
    }

    /// Distance (m) to an object of known real width from its width in pixels.
    public static func distanceFromWidth(realWidth: Double, pixelWidth: Double,
                                         intrinsics k: CameraIntrinsics) -> Double? {
        guard pixelWidth > 0 else { return nil }
        return k.fx * realWidth / pixelWidth
    }

    /// Lateral offset (m, positive = right) of image column `x` at forward distance `d`.
    public static func lateralOffset(imageColumn x: Double, distance d: Double,
                                     intrinsics k: CameraIntrinsics) -> Double {
        (x - k.cx) * d / k.fx
    }

    /// Image pixel of a point given in the road frame: origin at the camera, x right, y down,
    /// z forward, with the road at y = camera height. Nil behind (or almost at) the camera.
    public static func project(x: Double, y: Double, z: Double, pitch: Double, roll: Double = 0,
                               intrinsics k: CameraIntrinsics) -> (x: Double, y: Double)? {
        // Pitch (camera looking down) about the x axis, then roll about the optical axis.
        let yc = y * cos(pitch) - z * sin(pitch)
        let zc = y * sin(pitch) + z * cos(pitch)
        guard zc > 0.2 else { return nil }
        let xr = x * cos(roll) - yc * sin(roll)
        let yr = x * sin(roll) + yc * cos(roll)
        return (k.cx + k.fx * xr / zc, k.cy + k.fy * yr / zc)
    }

    /// Time to collision (s) from the growth of an object's image size between two observations.
    /// Returns nil when the object is not getting closer.
    public static func timeToCollision(previousSize: Double, currentSize: Double, dt: Double) -> Double? {
        guard previousSize > 0, dt > 0 else { return nil }
        let scale = currentSize / previousSize
        guard scale > 1 + 1e-6 else { return nil }
        return dt / (scale - 1)
    }
}

extension CameraIntrinsics {
    /// The same camera with "straight ahead" moved sideways by `heading` (slope, positive = right
    /// of the image centre), for a phone that doesn't point exactly along the car.
    public func turned(by heading: Double) -> CameraIntrinsics {
        var k = self
        k.cx += heading * k.fx
        return k
    }
}
