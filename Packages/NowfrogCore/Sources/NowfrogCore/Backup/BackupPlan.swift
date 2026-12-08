import Foundation

/// One file of the user's Documents folder, as seen by the backup.
public struct BackupEntry: Codable, Equatable, Sendable {
    /// Relative to Documents, "/"-separated, not percent-encoded.
    public var path: String
    public var sha256: String
    public var size: Int

    public init(path: String, sha256: String, size: Int) {
        self.path = path
        self.sha256 = sha256
        self.size = size
    }
}

public struct BackupPlan: Equatable, Sendable {
    public var upload: [String]
    public var delete: [String]

    public init(upload: [String], delete: [String]) {
        self.upload = upload
        self.delete = delete
    }
}

public enum BackupPlanner {
    /// Every regular file under `documents`, skipping anything whose name starts with "." (and its contents).
    public static func scan(documents: URL) throws -> [BackupEntry] {
        var result: [BackupEntry] = []
        try walk(documents, prefix: "", into: &result)
        return result.sorted { $0.path < $1.path }
    }

    private static func walk(_ dir: URL, prefix: String, into result: inout [BackupEntry]) throws {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: dir.path) where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            // NFC: iOS lists names decomposed; one file must map to one backup key on every platform.
            let clean = name.precomposedStringWithCanonicalMapping
            let path = prefix.isEmpty ? clean : "\(prefix)/\(clean)"
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                try walk(url, prefix: path, into: &result)
            } else {
                let data = try Data(contentsOf: url)
                result.append(BackupEntry(path: path, sha256: SHA256.hex(data), size: data.count))
            }
        }
    }

    /// Upload what is new or changed locally, delete what exists only remotely.
    public static func plan(local: [BackupEntry], remote: [BackupEntry]) -> BackupPlan {
        let remoteHash = Dictionary(remote.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a })
        let localPaths = Set(local.map(\.path))
        let upload = local.filter { remoteHash[$0.path] != $0.sha256 }.map(\.path).sorted()
        let delete = remote.map(\.path).filter { !localPaths.contains($0) }.sorted()
        return BackupPlan(upload: upload, delete: delete)
    }
}
