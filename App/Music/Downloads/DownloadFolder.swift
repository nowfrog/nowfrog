import Foundation
import NowfrogCore

/// A folder of downloaded files addressed by name only (SF `downloadFiles.ts`): the database never stores paths.
/// Downloads in Application Support/music/downloads, offline artwork in …/artwork; both excluded from iCloud backup.
struct DownloadFolder: Sendable {
    let url: URL

    init(_ url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    func file(_ name: String) -> URL { url.appendingPathComponent(name, isDirectory: false) }

    func list() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path) }

    func size(_ name: String) -> Int? {
        guard let n = try? FileManager.default.attributesOfItem(atPath: file(name).path)[.size] as? NSNumber else { return nil }
        return n.intValue
    }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    /// No error if the file is not there.
    func remove(_ name: String) throws {
        guard exists(name) else { return }
        try FileManager.default.removeItem(at: file(name))
    }

    func write(_ name: String, _ data: Data) throws { try data.write(to: file(name), options: .atomic) }

    /// Appends `source` to the end of `target` in 1 MiB blocks (parts are up to 8 MiB).
    func append(_ target: String, _ source: String) throws {
        let out = try FileHandle(forWritingTo: file(target))
        defer { try? out.close() }
        try out.seekToEnd()
        let input = try FileHandle(forReadingFrom: file(source))
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
    }

    /// Renames, replacing the destination if present.
    func rename(_ from: String, _ to: String) throws {
        if exists(to) { try FileManager.default.removeItem(at: file(to)) }
        try FileManager.default.moveItem(at: file(from), to: file(to))
    }

    func excludeFromBackup(_ name: String) throws {
        var f = file(name)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try f.setResourceValues(values)
    }

    /// Free bytes for important data (what iOS can free counts); nil when unknown (the space check is skipped).
    func availableBytes() -> Double? {
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        else { return nil }
        return Double(v)
    }
}

/// One Range request saved into a file of the folder, with progress (bytes written so far of this part). Cancelled
/// with the calling task. A non-206/200 status, a short body or a network error throw (classified by the queue).
enum RangePartFetcher {
    /// Size of the file from a one-byte Range request (`Content-Range: bytes 0-0/<size>`), when YouTube did not report
    /// it (SF streamForDownload). nil = the server did not say (the downloader then fetches it in one piece); a timeout
    /// (15 s, SF PROBE_TIMEOUT_MS) or a network error throws an interruption, retried without using an attempt.
    static func probeLength(_ url: String, session: URLSession = .shared) async throws -> Int? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 15)
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: req)
        } catch let e as URLError {
            throw DownloadError(kind: e.code == .timedOut ? .interrupted : DownloadScheduler.failureKind(e),
                                message: e.code == .timedOut ? "Size request timed out" : e.localizedDescription)
        }
        guard let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range"),
              let total = range.split(separator: "/").last.flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), total > 0
        else { return nil }
        return total
    }

    static func download(url: URL, start: Int, end: Int, to destination: URL, session: URLSession = .shared,
                         onProgress: @Sendable (Int) -> Void) async throws {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206 || (status == 200 && start == 0) else { throw RangeDownloadError.status(status) }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        var buffer = Data()
        buffer.reserveCapacity(1 << 16)
        var written = 0
        let expected = end - start + 1
        for try await byte in bytes {
            buffer.append(byte)
            // a 200 answer to a Range request sends the whole file: keep only this part
            if written + buffer.count >= expected { break }
            if buffer.count >= 1 << 16 {
                try out.write(contentsOf: buffer)
                written += buffer.count
                buffer.removeAll(keepingCapacity: true)
                onProgress(written)
                try Task.checkCancellation()
            }
        }
        if !buffer.isEmpty { try out.write(contentsOf: buffer); written += buffer.count }
        // the connection ended early: a network interruption, retried by the queue
        guard written == expected else {
            throw DownloadError(kind: .interrupted, message: "Download interrupted (\(written) of \(expected) bytes)")
        }
        onProgress(written)
    }
}
