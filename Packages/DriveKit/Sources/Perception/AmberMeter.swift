import CoreVideo
import DriveCore
import Foundation

/// Share of amber (turn-signal coloured) pixels on the left and right of a vehicle's box, read
/// straight from the frame: no model. Seen from behind, the car's own left lamp is on the image's
/// left. Blinking is found over time by the world model (`TurnSignalDetector`).
///
/// Reads the camera's 4:2:0 full-range YCbCr buffers (live) and 32BGRA (replay).
public enum AmberMeter {
    /// Rows of the box searched (the lamps' height on cars, vans and buses), as fractions.
    static let rows = 0.25...0.875
    /// Width of each side's strip, as a fraction of the box.
    static let side = 1.0 / 3
    /// Samples across one side's strip (and about as many down).
    static let samples = 16

    /// (left, right) amber shares 0…1 for a box (normalised, top-left origin); nil for formats it
    /// can't read.
    public static func measure(_ buffer: CVPixelBuffer, x: Double, y: Double, w: Double, h: Double)
        -> (left: Double, right: Double)? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let read: (Int, Int) -> (Double, Double, Double)
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
                  let cBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
            let full = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            let yRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), cRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            let luma = yBase.assumingMemoryBound(to: UInt8.self), chroma = cBase.assumingMemoryBound(to: UInt8.self)
            read = { px, py in
                var l = Double(luma[py * yRow + px])
                let c = (py / 2) * cRow + (px / 2) * 2
                var cb = Double(chroma[c]) - 128, cr = Double(chroma[c + 1]) - 128
                if !full { l = (l - 16) * 255 / 219; cb *= 255 / 224; cr *= 255 / 224 }
                // BT.709 (the camera's HD colour space).
                return ((l + 1.5748 * cr) / 255, (l - 0.1873 * cb - 0.4681 * cr) / 255, (l + 1.8556 * cb) / 255)
            }
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
            let row = CVPixelBufferGetBytesPerRow(buffer)
            let p = base.assumingMemoryBound(to: UInt8.self)
            read = { px, py in
                let o = py * row + px * 4
                return (Double(p[o + 2]) / 255, Double(p[o + 1]) / 255, Double(p[o]) / 255)
            }
        default:
            return nil
        }
        let x0 = max(0, x) * Double(width), x1 = min(1, x + w) * Double(width)
        let y0 = max(0, y + h * rows.lowerBound) * Double(height), y1 = min(1, y + h * rows.upperBound) * Double(height)
        guard x1 - x0 >= 6, y1 - y0 >= 4 else { return nil }
        let stripW = (x1 - x0) * side
        let step = max(1, stripW / Double(samples))
        func share(from sx: Double) -> Double {
            var amber = 0, total = 0
            var py = y0
            while py < y1 {
                var px = sx
                while px < sx + stripW {
                    let (r, g, b) = read(min(width - 1, Int(px)), min(height - 1, Int(py)))
                    if isAmber(r, g, b) { amber += 1 }
                    total += 1
                    px += step
                }
                py += step
            }
            return total > 0 ? Double(amber) / Double(total) : 0
        }
        return (share(from: x0), share(from: x1 - stripW))
    }

    /// Bright orange: red strongest, green well below it but far from zero, little blue. Same
    /// test as `ml` (scratch feasibility check, 14 Dec): blinking found at 1.6 Hz on real drives.
    static func isAmber(_ r: Double, _ g: Double, _ b: Double) -> Bool {
        // Lit red lamps bloom to orange at their edges (g up to ~0.4 r); indicators are g ≈ 0.5–0.75 r.
        r > 0.55 && g > 0.45 * r && g < 0.85 * r && b < 0.5 * r
    }
}
