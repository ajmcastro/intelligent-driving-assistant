import DriveCore
import Foundation
import Perception

/// `ida-replay compare <folder A> <folder B>`: two runs of `detect --road` over the same drive (e.g.
/// the app's models against 8-bit ones), frame by frame: object agreement overall and per class,
/// and how often signs, light states and brake lamps were read in each.
func runCompare(_ args: [String]) throws {
    let folders = args.dropFirst().filter { !$0.hasPrefix("--") }.map { URL(filePath: $0, directoryHint: .isDirectory) }
    guard folders.count == 2 else { throw CLIError(description: "Give two detection folders (each with detections.jsonl).") }
    let det = try folders.map { try JSONLines.readIfPresent(DetectionFrame.self, from: $0.appending(path: SessionLayout.detections)) }
    let road = try folders.map { try JSONLines.readIfPresent(RoadFrame.self, from: $0.appending(path: SessionLayout.road)) }
    print("A: \(folders[0].path)\nB: \(folders[1].path)\n")
    print("Objects (confidence ≥ 0.5, same class and IoU ≥ 0.5):")
    print(DetectionComparison(det[0], det[1]))
    print("\n  class            A        B        agreement  mean IoU")
    let classes = Set(det.flatMap { $0.flatMap { $0.det.map(\.cls) } })
    for cls in classes.sorted(by: { $0.rawValue < $1.rawValue }) {
        let only = det.map { frames in frames.map { DetectionFrame(t: $0.t, i: $0.i, ms: $0.ms, det: $0.det.filter { $0.cls == cls }) } }
        let c = DetectionComparison(only[0], only[1])
        guard c.objectsA + c.objectsB > 0 else { continue }
        print("  " + cls.rawValue.padding(toLength: 16, withPad: " ", startingAt: 0)
              + "\(c.objectsA)".padding(toLength: 9, withPad: " ", startingAt: 0)
              + "\(c.objectsB)".padding(toLength: 9, withPad: " ", startingAt: 0)
              + "\(f(c.agreement * 100, 1)) %".padding(toLength: 11, withPad: " ", startingAt: 0) + f(c.meanIoU, 2))
    }
    guard !road[0].isEmpty, !road[1].isEmpty else { return }
    // Road reads paired by frame time: same sign classes, same light states, brake lamps on.
    var byTime: [Int64: RoadFrame] = [:]
    for r in road[1] { byTime[Int64((r.t * 1_000_000).rounded())] = r }
    var n = 0, signs = (a: 0, b: 0, same: 0), lights = (a: 0, b: 0, same: 0), lamps = (a: 0, b: 0), lanes = (a: 0, b: 0)
    for a in road[0] {
        guard let b = byTime[Int64((a.t * 1_000_000).rounded())] else { continue }
        n += 1
        signs.a += a.signs.count
        signs.b += b.signs.count
        signs.same += a.signs.filter { s in b.signs.contains { $0.cls == s.cls && abs($0.x - s.x) < 0.02 && abs($0.y - s.y) < 0.02 } }.count
        lights.a += a.lights.count
        lights.b += b.lights.count
        lights.same += a.lights.filter { l in b.lights.contains { $0.state == l.state && abs($0.x - l.x) < 0.02 && abs($0.y - l.y) < 0.02 } }.count
        lamps.a += (a.lamps ?? []).filter { $0.p >= 0.5 }.count
        lamps.b += (b.lamps ?? []).filter { $0.p >= 0.5 }.count
        lanes.a += a.lanes.count
        lanes.b += b.lanes.count
    }
    print("\nRoad reads on \(n) frames (A / B, same in both):")
    print("  signs (class)     \(signs.a) / \(signs.b), same \(signs.same)")
    print("  lights (state)    \(lights.a) / \(lights.b), same \(lights.same)")
    print("  brake lamps on    \(lamps.a) / \(lamps.b)")
    print("  lane lines        \(lanes.a) / \(lanes.b)")
}
