import CoreML
import CoreVideo
import Foundation

/// `ida-replay bench <folder> [<folder>…]`: times every Core ML model in each folder on this Mac
/// (Neural Engine allowed, as the app runs them) with a blank input of the right shape, side by side.
/// The Mac's Neural Engine is not the phone's, so read the columns against each other; the phone's
/// own figures come from Xcode's Core ML performance report (docs/05-ml-pipeline.md).
func runBench(_ args: [String]) async throws {
    let values = Set(["--runs", "--units"].compactMap { option($0, in: args) })
    let folders = args.dropFirst().filter { !$0.hasPrefix("--") && !values.contains($0) }
        .map { URL(filePath: $0, directoryHint: .isDirectory) }
    guard !folders.isEmpty else { throw CLIError(description: "Give one or more folders of .mlpackage models.") }
    let runs = Int(option("--runs", in: args) ?? "50") ?? 50
    let units: MLComputeUnits = switch option("--units", in: args) {
    case "cpu": .cpuOnly
    case "gpu": .cpuAndGPU
    case "ane": .cpuAndNeuralEngine
    default: .all
    }
    var names = Set<String>()
    for folder in folders {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for u in items where u.pathExtension == "mlpackage" { names.insert(u.deletingPathExtension().lastPathComponent) }
    }
    print("Median (p90) milliseconds per prediction, \(runs) runs after 5 warm-up, compute units \(option("--units", in: args) ?? "all"):")
    print("model".padding(toLength: 22, withPad: " ", startingAt: 0)
          + folders.map { $0.lastPathComponent.padding(toLength: 18, withPad: " ", startingAt: 0) }.joined())
    for name in names.sorted() {
        var row = name.padding(toLength: 22, withPad: " ", startingAt: 0)
        for folder in folders {
            let url = folder.appending(path: "\(name).mlpackage")
            guard FileManager.default.fileExists(atPath: url.path) else { row += "–".padding(toLength: 18, withPad: " ", startingAt: 0); continue }
            do {
                let ms = try await time(url, runs: runs, units: units)
                row += "\(f(ms.median, 2)) (\(f(ms.p90, 2)))".padding(toLength: 18, withPad: " ", startingAt: 0)
            } catch {
                row += "error".padding(toLength: 18, withPad: " ", startingAt: 0)
                FileHandle.standardError.write(Data("\(name): \(error)\n".utf8))
            }
        }
        print(row)
    }
}

private func time(_ package: URL, runs: Int, units: MLComputeUnits) async throws -> (median: Double, p90: Double) {
    let compiled = try await MLModel.compileModel(at: package)
    defer { try? FileManager.default.removeItem(at: compiled) }
    let config = MLModelConfiguration()
    config.computeUnits = units
    let model = try MLModel(contentsOf: compiled, configuration: config)
    let input = try blankInput(model.modelDescription)
    var ms: [Double] = []
    for i in 0..<(runs + 5) {
        let start = DispatchTime.now().uptimeNanoseconds
        _ = try await model.prediction(from: input)
        if i >= 5 { ms.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) }
    }
    ms.sort()
    return (ms[ms.count / 2], ms[min(ms.count - 1, Int(Double(ms.count) * 0.9))])
}

/// Mid-grey images, zero arrays and 0.5 scalars (the detectors' optional IoU and confidence thresholds).
private func blankInput(_ d: MLModelDescription) throws -> MLFeatureProvider {
    var values: [String: MLFeatureValue] = [:]
    for (name, f) in d.inputDescriptionsByName {
        switch f.type {
        case .image:
            guard let c = f.imageConstraint else { continue }
            var pb: CVPixelBuffer?
            let format = c.pixelFormatType == 0 ? kCVPixelFormatType_32BGRA : c.pixelFormatType
            CVPixelBufferCreate(nil, c.pixelsWide, c.pixelsHigh, format,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            guard let pb else { throw CLIError(description: "Can't make a \(c.pixelsWide)x\(c.pixelsHigh) image for \(name).") }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb) {
                memset(base, 128, CVPixelBufferGetDataSize(pb))
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            values[name] = MLFeatureValue(pixelBuffer: pb)
        case .multiArray:
            guard let c = f.multiArrayConstraint else { continue }
            let a = try MLMultiArray(shape: c.shape, dataType: c.dataType)
            values[name] = MLFeatureValue(multiArray: a)
        case .double:
            values[name] = MLFeatureValue(double: 0.5)
        default:
            continue
        }
    }
    return try MLDictionaryFeatureProvider(dictionary: values)
}
