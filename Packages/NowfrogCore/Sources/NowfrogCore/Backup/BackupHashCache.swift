import Foundation

/// The hashes of the files as the last backup scan read them, so that a scan reads only the files that changed (size or
/// modification date) since. Kept as one JSON file outside Documents: it is never backed up, and a missing or damaged
/// one only means that everything is read again. Not thread-safe: one scan at a time uses it.
public final class BackupHashCache {
    /// What tells a file that changed from one that did not.
    struct Stamp: Equatable {
        var size: Int
        /// Seconds since the reference date.
        var modified: Double

        /// nil when the file cannot be told by these two (missing, a symbolic link…): it is read every time.
        init?(_ url: URL) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
                  a[.type] as? FileAttributeType == .typeRegular,
                  let size = (a[.size] as? NSNumber)?.intValue, let modified = a[.modificationDate] as? Date else { return nil }
            self.size = size
            self.modified = modified.timeIntervalSinceReferenceDate
        }
    }

    private struct Record: Codable {
        var size: Int
        var modified: Double
        var sha256: String
    }

    private struct File: Codable {
        var version: Int
        var files: [String: Record]
    }

    private static let version = 1
    /// Saved during a scan after this much new work, so a scan that iOS ends halfway goes on from there.
    private static let saveEveryBytes = 64 << 20
    private static let saveEveryFiles = 500

    private let file: URL?
    private var files: [String: Record] = [:]
    private var dirty = false
    private var unsavedBytes = 0
    private var unsavedFiles = 0
    /// Files read and hashed (not found here) since this cache was opened.
    private(set) var filesHashed = 0

    /// `file` nil: in memory only.
    public init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let read = try? JSONDecoder().decode(File.self, from: data),
           read.version == Self.version {
            files = read.files
        }
    }

    func hash(_ path: String, _ stamp: Stamp) -> String? {
        guard let r = files[path], r.size == stamp.size, r.modified == stamp.modified else { return nil }
        return r.sha256
    }

    func store(_ path: String, _ stamp: Stamp, _ sha256: String) {
        files[path] = Record(size: stamp.size, modified: stamp.modified, sha256: sha256)
        dirty = true
        unsavedBytes += stamp.size
        unsavedFiles += 1
        if unsavedBytes >= Self.saveEveryBytes || unsavedFiles >= Self.saveEveryFiles { save() }
    }

    func forget(_ path: String) {
        if files.removeValue(forKey: path) != nil { dirty = true }
    }

    /// After a complete scan: forgets the files that are gone.
    func prune(keeping paths: Set<String>) {
        let before = files.count
        files = files.filter { paths.contains($0.key) }
        if files.count != before { dirty = true }
    }

    func save() {
        guard dirty, let file else { return }
        unsavedBytes = 0
        unsavedFiles = 0
        guard let data = try? JSONEncoder().encode(File(version: Self.version, files: files)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: file, options: .atomic)) != nil { dirty = false }
    }

    /// Hash and size of the file at `url`: from the cache when it has not changed, read otherwise.
    func entry(_ path: String, at url: URL, check: () throws -> Void) throws -> BackupEntry {
        let before = Stamp(url)
        if let before, let known = hash(path, before) { return BackupEntry(path: path, sha256: known, size: before.size) }
        let read = try SHA256.file(url, check: check)
        filesHashed += 1
        // written to while it was read: not remembered, so the next scan reads it again
        if let before, before.size == read.size, Stamp(url) == before { store(path, before, read.hex) }
        return BackupEntry(path: path, sha256: read.hex, size: read.size)
    }

    /// The bytes of a file to upload with their hash: the scan's when the file has not changed since, else computed on
    /// these bytes (the hash always belongs to the bytes returned).
    func contents(_ path: String, at url: URL) throws -> (data: Data, sha256: String) {
        let before = Stamp(url)
        let data = try pooled { try Data(contentsOf: url) }
        if let before, before.size == data.count, Stamp(url) == before, let known = hash(path, before) { return (data, known) }
        return (data, SHA256.hex(data))
    }
}
