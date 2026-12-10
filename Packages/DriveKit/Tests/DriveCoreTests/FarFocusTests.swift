import CoreVideo
import Testing
@testable import DriveCore

@Suite struct FarFocusTests {
    /// Runs a sweep on a lens that is sharpest at `peak`.
    func sweep(peak: Double) -> Double? {
        var focus = FarFocus()
        var lens = 0.2  // starts on the windshield
        for _ in 0..<200 {
            switch focus.next(sharpness: 0.5 - 2 * abs(lens - peak)) {
            case .wait: break
            case .move(let p): lens = p
            case .done(let p): return p
            }
        }
        return nil
    }

    @Test func locksTheSharpestFarPosition() throws {
        #expect(abs(try #require(sweep(peak: 0.82)) - 0.82) < 0.03)
        #expect(abs(try #require(sweep(peak: 1.0)) - 1.0) < 0.03)
        // Even if the glass would be sharper, only far positions are tried.
        #expect(try #require(sweep(peak: 0.2)) >= 0.70)
    }

    @Test func equallySharpPositionsGiveTheMiddleOne() {
        #expect(FarFocus.best([0.1, 0.1, 0.5, 0.5, 0.5, 0.5, 0.5, 0.1]) == 0.86)
    }

    /// Vertical bars whose edges are `ramp` pixels wide.
    func bars(ramp: Int) throws -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &pb)
        let b = try #require(pb)
        CVPixelBufferLockBaseAddress(b, [])
        defer { CVPixelBufferUnlockBaseAddress(b, []) }
        let p = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        for y in 0..<360 {
            for x in 0..<640 {
                let phase = x % 80
                let up = min(1, Double(phase) / Double(ramp)), down = min(1, Double(max(0, phase - 40)) / Double(ramp))
                p[y * stride + x] = UInt8(40 + 160 * (up - down))
            }
        }
        return b
    }

    @Test func blurLowersSharpness() throws {
        let sharp = try #require(FarFocus.sharpness(bars(ramp: 1))), soft = try #require(FarFocus.sharpness(bars(ramp: 12)))
        #expect(sharp > 0.9 && soft < 0.3)
    }
}
