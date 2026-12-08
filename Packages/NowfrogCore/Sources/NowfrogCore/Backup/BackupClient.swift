import Foundation

public struct BackupReport: Equatable, Sendable {
    public var uploaded: Int
    public var deleted: Int
    /// Paths that could not be uploaded or deleted this time; they are retried on the next backup.
    public var failed: [String]
    /// Over the size limit: never uploaded, not retried.
    public var tooLarge: [String]

    public init(uploaded: Int, deleted: Int, failed: [String], tooLarge: [String] = []) {
        self.uploaded = uploaded
        self.deleted = deleted
        self.failed = failed
        self.tooLarge = tooLarge
    }
}

/// Mirrors the user's Documents folder to the nowfrog Worker (R2), file by file.
public actor BackupClient {
    private let api: APIClient
    private let documents: URL
    private let monitor: ConnectionMonitor
    private let allowDeletes: Bool
    private let maxFileSize: Int

    /// `allowDeletes`: false until this install has restored from (or found empty) the remote backup, so a fresh
    /// install with an empty Documents folder never wipes the backup.
    public init(api: APIClient, documents: URL, monitor: ConnectionMonitor, allowDeletes: Bool = true, maxFileSize: Int = 90_000_000) {
        self.api = api
        self.documents = documents
        self.monitor = monitor
        self.allowDeletes = allowDeletes
        self.maxFileSize = maxFileSize
    }

    public func remoteIsEmpty() async throws -> Bool {
        let remote: [BackupEntry] = try await api.get("backup/manifest")
        return remote.isEmpty
    }

    private func filePath(_ path: String) -> String { "backup/files/" + PathEncoding.encodeSegments(path) }

    public func backup(now: Date) async -> BackupReport {
        var report = BackupReport(uploaded: 0, deleted: 0, failed: [])
        let plan: BackupPlan
        var sizes: [String: Int] = [:]
        do {
            let local = try BackupPlanner.scan(documents: documents)
            for e in local { sizes[e.path] = e.size }
            let remote: [BackupEntry] = try await api.get("backup/manifest")
            plan = BackupPlanner.plan(local: local, remote: remote)
        } catch {
            await monitor.recordFailure(.nowfrog, error: Self.apiError(error), pending: 0)
            return report
        }

        var lastError: APIError?
        for path in plan.upload {
            if (sizes[path] ?? 0) > maxFileSize {
                report.tooLarge.append(path)
                continue
            }
            do {
                let data = try Data(contentsOf: documents.appendingPathComponent(path))
                _ = try await api.raw("PUT", filePath(path), body: data,
                                      headers: ["Content-Type": "application/octet-stream", "x-sha256": SHA256.hex(data)])
                report.uploaded += 1
            } catch {
                report.failed.append(path)
                lastError = Self.apiError(error)
                if lastError == .unauthorized || lastError == .offline { break }
            }
        }
        if allowDeletes && lastError != .unauthorized && lastError != .offline {
            for path in plan.delete {
                do {
                    _ = try await api.raw("DELETE", filePath(path), body: nil, headers: [:])
                    report.deleted += 1
                } catch {
                    report.failed.append(path)
                    lastError = Self.apiError(error)
                }
            }
        }

        if let lastError {
            await monitor.recordFailure(.nowfrog, error: lastError, pending: report.failed.count)
        } else {
            await monitor.recordSuccess(.nowfrog, at: now, pending: 0)
        }
        return report
    }

    /// Downloads every backed-up file that is missing under `target`. Existing local files are never overwritten.
    public func restore(into target: URL) async throws -> Int {
        let remote: [BackupEntry] = try await api.get("backup/manifest")
        var written = 0
        for entry in remote {
            if try await download(entry.path, into: target) { written += 1 }
        }
        return written
    }

    /// Downloads one backed-up file (a path relative to Documents, e.g. `Profile/profile.json`) when it exists in the
    /// backup and is missing under `target`. Returns whether it was written; an existing local file is never overwritten.
    public func restoreFile(_ path: String, into target: URL) async throws -> Bool {
        guard Self.isSafe(path) else { return false }
        let remote: [BackupEntry] = try await api.get("backup/manifest")
        guard remote.contains(where: { $0.path == path }) else { return false }
        return try await download(path, into: target)
    }

    private static func isSafe(_ path: String) -> Bool {
        !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private func download(_ path: String, into target: URL) async throws -> Bool {
        guard Self.isSafe(path) else { return false }
        let fm = FileManager.default
        let url = target.appendingPathComponent(path)
        if fm.fileExists(atPath: url.path) { return false }
        let response = try await api.raw("GET", filePath(path), body: nil, headers: ["Accept": "*/*"])
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try response.body.write(to: url, options: .atomic)
        return true
    }

    static func apiError(_ error: Error) -> APIError {
        (error as? APIError) ?? .decoding(String(describing: error))
    }
}
