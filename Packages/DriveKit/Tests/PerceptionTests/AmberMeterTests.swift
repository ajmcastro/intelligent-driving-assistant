import CoreVideo
import Testing
@testable import Perception

/// Amber shares read from a BGRA frame.
@Suite struct AmberMeterTests {
    @Test func amberOnTheRightOfABoxIsFound() throws {
        let w = 200, h = 100
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &pb)
        let buffer = try #require(pb)
        CVPixelBufferLockBaseAddress(buffer, [])
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let p = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            for x in 0..<w {
                let o = y * row + x * 4
                // Grey car, with an amber lamp in the right third of the box x 50…150.
                let lamp = (125..<150).contains(x) && (40..<70).contains(y)
                (p[o], p[o + 1], p[o + 2], p[o + 3]) = lamp ? (20, 150, 250, 255) : (90, 90, 90, 255)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let s = try #require(AmberMeter.measure(buffer, x: 0.25, y: 0.2, w: 0.5, h: 0.6))
        #expect(s.left == 0)
        #expect(s.right > 0.3)
        #expect(AmberMeter.isAmber(1, 0.6, 0.1))
        #expect(!AmberMeter.isAmber(1, 0.15, 0.1))  // red (a brake lamp)
        #expect(!AmberMeter.isAmber(1, 0.95, 0.6))  // white-yellow (a headlight)
    }
}
