import Foundation

public struct BackupReport: Equatable, Sendable {
    public var uploaded: Int
    public var deleted: Int
    /// Paths that could not be uploaded or deleted this time; they are retried on the next backup.
    public var failed: [String]
    /// Over the size limit: never uploaded, not retried.
    public var tooLarge: [String]
    /// Stopped before the end (the app left the foreground): the rest is for the next backup.
    public var interrupted: Bool

    public init(uploaded: Int, deleted: Int, failed: [String], tooLarge: [String] = [], interrupted: Bool = false) {
        self.uploaded = uploaded
        self.deleted = deleted
        self.failed = failed
        self.tooLarge = tooLarge
        self.interrupted = interrupted
    }
}

/// Mirrors the user's Documents folder to the nowfrog Worker (R2), file by file.
public actor BackupClient {
    private let api: APIClient
    private let documents: URL
    private let monitor: ConnectionMonitor
    private let allowDeletes: Bool
    /// Largest file sent or read back in one request (the Workers limit is 100 MB); bigger ones go in parts.
    private let maxFileSize: Int
    /// Size of each part of a bigger file: one part is read into memory at a time, on the phone and in the Worker.
    private let partSize: Int
    private let hashCache: URL?

    /// `allowDeletes`: false until this install has restored from (or found empty) the remote backup, so a fresh
    /// install with an empty Documents folder never wipes the backup. `hashCache`: where the hashes of unchanged files
    /// are kept between backups (see BackupHashCache), outside `documents`; nil reads every file every time.
    public init(api: APIClient, documents: URL, monitor: ConnectionMonitor, allowDeletes: Bool = true, maxFileSize: Int = 90_000_000,
                partSize: Int = 32 << 20, hashCache: URL? = nil) {
        self.api = api
        self.documents = documents
        self.monitor = monitor
        self.allowDeletes = allowDeletes
        self.maxFileSize = maxFileSize
        self.partSize = partSize
        self.hashCache = hashCache
    }

    public func remoteIsEmpty() async throws -> Bool {
        let remote: [BackupEntry] = try await api.get("backup/manifest")
        return remote.isEmpty
    }

    private func filePath(_ path: String) -> String { "backup/files/" + PathEncoding.encodeSegments(path) }

    /// `shouldStop` is asked all through the scan and between requests (as is the task's cancellation): once true, the
    /// scan ends at once, a request being sent is let finish, and the report is `interrupted`. Files already uploaded
    /// or hashed are not done again by the next backup. Nothing is deleted unless the scan was complete.
    public func backup(now: Date, shouldStop: @Sendable () -> Bool = { false }) async -> BackupReport {
        var report = BackupReport(uploaded: 0, deleted: 0, failed: [])
        let cache = BackupHashCache(file: hashCache)
        defer { cache.save() }
        func halted() -> Bool { shouldStop() || Task.isCancelled }
        let plan: BackupPlan
        var sizes: [String: Int] = [:]
        var hashes: [String: String] = [:]
        do {
            let local = try BackupPlanner.scan(documents: documents, cache: cache) { if halted() { throw CancellationError() } }
            for e in local {
                sizes[e.path] = e.size
                hashes[e.path] = e.sha256
            }
            let remote: [BackupEntry] = try await api.get("backup/manifest")
            plan = BackupPlanner.plan(local: local, remote: remote)
        } catch {
            if error is CancellationError || Task.isCancelled {
                report.interrupted = true
                return report
            }
            await monitor.recordFailure(.nowfrog, error: Self.apiError(error), pending: 0)
            return report
        }

        var lastError: APIError?
        for path in plan.upload {
            if halted() {
                report.interrupted = true
                break
            }
            do {
                let url = documents.appendingPathComponent(path)
                if (sizes[path] ?? 0) > maxFileSize, let sha = hashes[path] {
                    try await uploadInParts(path, from: url, sha256: sha, halted: halted)
                } else {
                    let file = try cache.contents(path, at: url)
                    _ = try await api.raw("PUT", filePath(path), body: file.data,
                                          headers: ["Content-Type": "application/octet-stream", "x-sha256": file.sha256])
                }
                report.uploaded += 1
            } catch {
                if Task.isCancelled {
                    report.interrupted = true
                    break
                }
                // refused, perhaps for its hash: read the file again next time
                if case APIError.rejected = error { cache.forget(path) }
                report.failed.append(path)
                lastError = Self.apiError(error)
                if lastError == .unauthorized || lastError == .offline { break }
            }
        }
        if allowDeletes && !report.interrupted && lastError != .unauthorized && lastError != .offline {
            for path in plan.delete {
                if halted() {
                    report.interrupted = true
                    break
                }
                do {
                    _ = try await api.raw("DELETE", filePath(path), body: nil, headers: [:])
                    report.deleted += 1
                } catch {
                    if Task.isCancelled {
                        report.interrupted = true
                        break
                    }
                    report.failed.append(path)
                    lastError = Self.apiError(error)
                }
            }
        }

        if let lastError {
            await monitor.recordFailure(.nowfrog, error: lastError, pending: report.failed.count)
        } else if !report.interrupted {
            await monitor.recordSuccess(.nowfrog, at: now, pending: 0)
        }
        return report
    }

    private struct Started: Decodable { let uploadId: String }
    private struct Part: Codable { let partNumber: Int; let etag: String }
    private struct Parts: Encodable { let parts: [Part] }

    /// A file too big for one request, as an R2 multipart upload: one part in memory at a time, each checked by the
    /// Worker against its own hash; the whole file's hash (from the scan) is kept as its metadata. Anything that goes
    /// wrong drops the upload, and the next backup sends the file again.
    private func uploadInParts(_ path: String, from url: URL, sha256: String, halted: () -> Bool) async throws {
        let route = "backup/uploads/" + PathEncoding.encodeSegments(path)
        let started = try JSONDecoder().decode(Started.self,
                                               from: try await api.raw("POST", route, body: nil, headers: ["x-sha256": sha256]).body)
        let id = started.uploadId
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var parts: [Part] = []
            while true {
                if halted() { throw CancellationError() }
                guard let chunk = try pooled({ try handle.read(upToCount: partSize) }), !chunk.isEmpty else { break }
                let sent = try await api.raw("PUT", route, query: ["uploadId": id, "part": String(parts.count + 1)], body: chunk,
                                             headers: ["Content-Type": "application/octet-stream", "x-sha256": SHA256.hex(chunk)])
                parts.append(try JSONDecoder().decode(Part.self, from: sent.body))
            }
            _ = try await api.raw("POST", route, query: ["uploadId": id, "complete": "1"],
                                  body: try JSONEncoder().encode(Parts(parts: parts)), headers: ["Content-Type": "application/json"])
        } catch {
            _ = try? await api.raw("DELETE", route, query: ["uploadId": id], body: nil, headers: [:])
            throw error
        }
    }

    /// Downloads every backed-up file that is missing under `target`. Existing local files are never overwritten.
    public func restore(into target: URL) async throws -> Int {
        let remote: [BackupEntry] = try await api.get("backup/manifest")
        var written = 0
        for entry in remote {
            if try await download(entry.path, size: entry.size, into: target) { written += 1 }
        }
        return written
    }

    /// Downloads one backed-up file (a path relative to Documents, e.g. `Profile/profile.json`) when it exists in the
    /// backup and is missing under `target`. Returns whether it was written; an existing local file is never overwritten.
    public func restoreFile(_ path: String, into target: URL) async throws -> Bool {
        guard Self.isSafe(path) else { return false }
        let remote: [BackupEntry] = try await api.get("backup/manifest")
        guard let entry = remote.first(where: { $0.path == path }) else { return false }
        return try await download(path, size: entry.size, into: target)
    }

    private static func isSafe(_ path: String) -> Bool {
        !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private func download(_ path: String, size: Int, into target: URL) async throws -> Bool {
        guard Self.isSafe(path) else { return false }
        let fm = FileManager.default
        let url = target.appendingPathComponent(path)
        if fm.fileExists(atPath: url.path) { return false }
        if size > maxFileSize {
            try await downloadInPieces(path, size: size, to: url)
            return true
        }
        let response = try await api.raw("GET", filePath(path), body: nil, headers: ["Accept": "*/*"])
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try response.body.write(to: url, options: .atomic)
        return true
    }

    /// A big file read back a piece at a time into a hidden file next to it (backups skip names starting with "."),
    /// then moved into place: a restore cut short never leaves half a file under the real name.
    private func downloadInPieces(_ path: String, size: Int, to url: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).restoring")
        try? fm.removeItem(at: temp)
        guard fm.createFile(atPath: temp.path, contents: nil) else { throw APIError.decoding("cannot write \(path)") }
        do {
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            var offset = 0
            while offset < size {
                let length = min(partSize, size - offset)
                let piece = try await api.raw("GET", filePath(path), query: ["offset": String(offset), "length": String(length)],
                                              body: nil, headers: ["Accept": "*/*"])
                guard piece.body.count == length else { throw APIError.decoding("short read of \(path)") }
                try handle.write(contentsOf: piece.body)
                offset += length
            }
            try handle.close()
            try fm.moveItem(at: temp, to: url)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    static func apiError(_ error: Error) -> APIError {
        (error as? APIError) ?? .decoding(String(describing: error))
    }
}
