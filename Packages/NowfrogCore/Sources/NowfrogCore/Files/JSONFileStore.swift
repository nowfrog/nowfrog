import Foundation

public enum JSONFileError: Error, Equatable {
    /// The file could not be decoded; it was moved aside so it can be inspected and nothing overwrites it.
    case corrupt(movedTo: URL)
}

/// Reads and writes Codable values as `<name>.json` files, atomically.
public struct JSONFileStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    func fileURL(_ name: String) -> URL { directory.appendingPathComponent("\(name).json") }

    public func read<T: Decodable>(_ type: T.Type, name: String) throws -> T? {
        let url = fileURL(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        do {
            return try Self.makeDecoder().decode(T.self, from: data)
        } catch is DecodingError {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let aside = directory.appendingPathComponent("\(name).json.corrupt-\(stamp)-\(UUID().uuidString.prefix(4))")
            try FileManager.default.moveItem(at: url, to: aside)
            throw JSONFileError.corrupt(movedTo: aside)
        }
    }

    public func write<T: Encodable>(_ value: T, name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.makeEncoder().encode(value)
        // .atomic writes a temporary file and renames it over the destination (all platforms).
        try data.write(to: fileURL(name), options: .atomic)
    }
}
