import Foundation

/// JSON Lines helpers: one JSON object per line, snake_case keys.
public enum JSONLines {
    public static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }

    public static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }

    /// Reads every line of `url` as `T`. Blank lines are skipped; a truncated last line (e.g. after
    /// a crash mid-write) is ignored rather than failing the whole file.
    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> [T] {
        let data = try Data(contentsOf: url)
        let decoder = makeDecoder()
        var result: [T] = []
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        for (index, line) in lines.enumerated() {
            do {
                result.append(try decoder.decode(T.self, from: Data(line)))
            } catch {
                if index == lines.count - 1 { break }  // tolerate a partial final line
                throw error
            }
        }
        return result
    }

    /// Reads `url` if it exists, else returns an empty array.
    public static func readIfPresent<T: Decodable>(_ type: T.Type, from url: URL) throws -> [T] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try read(type, from: url)
    }
}

/// Appends encodable values to a JSON Lines file, buffering writes.
///
/// Not thread-safe by itself: use it from one serial queue or actor.
public final class JSONLinesWriter {
    private let handle: FileHandle
    private let encoder = JSONLines.makeEncoder()
    private var buffer = Data()
    private let flushThreshold: Int
    public private(set) var count = 0

    public init(url: URL, flushThreshold: Int = 64 * 1024) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        self.flushThreshold = flushThreshold
    }

    public func append<T: Encodable>(_ value: T) throws {
        buffer.append(try encoder.encode(value))
        buffer.append(UInt8(ascii: "\n"))
        count += 1
        if buffer.count >= flushThreshold { try flush() }
    }

    public func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }

    public func close() throws {
        try flush()
        try handle.close()
    }
}
