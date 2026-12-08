import Foundation

public struct RangeChunk: Sendable {
    public let status: Int
    public let body: Data
    public let contentRange: String?
    public init(status: Int, body: Data, contentRange: String?) { self.status = status; self.body = body; self.contentRange = contentRange }
}

public enum RangeDownloadError: Error, Equatable, Sendable {
    /// Non-2xx answer to a Range request.
    case status(Int)
    case incomplete(got: Int, of: Int)
    /// Over `maxBytes` (declared or downloaded size).
    case tooLong(Int)
}

/// Whole-file download in Range blocks (googlevideo refuses requests without Range), as `download()` in
/// `SF/src/platform/audioEngine.ts`: Content-Range gives the total, a 200 means the whole file, a short block or a
/// 416 after the first block ends an unknown-size file.
public enum RangeDownloader {
    public static let chunkBytes = 4 * 1024 * 1024

    public typealias Fetch = @Sendable (_ start: Int, _ end: Int) async throws -> RangeChunk

    public static func download(knownLength: Int?, maxBytes: Int?, chunkBytes: Int = chunkBytes, fetch: Fetch) async throws -> Data {
        var total = knownLength.flatMap { $0 > 0 ? $0 : nil }
        var out = Data()
        func check(_ n: Int) throws { if let m = maxBytes, n > m { throw RangeDownloadError.tooLong(n) } }
        while total == nil || out.count < total! {
            try check(max(total ?? 0, out.count))
            let start = out.count
            let end = (total.map { min(start + chunkBytes, $0) } ?? start + chunkBytes) - 1
            let chunk: RangeChunk
            do {
                chunk = try await fetch(start, end)
            } catch RangeDownloadError.status(416) where total == nil && start > 0 {
                break
            }
            if chunk.status == 200 {
                try check(chunk.body.count)
                return chunk.body
            }
            guard chunk.status == 206 else { throw RangeDownloadError.status(chunk.status) }
            if total == nil, let cr = chunk.contentRange,
               let r = cr.range(of: #"/(\d+)\s*$"#, options: .regularExpression),
               let n = Int(cr[r].dropFirst().trimmingCharacters(in: .whitespaces)) {
                total = n
                try check(n)
            }
            if chunk.body.isEmpty { break }
            out.append(chunk.body)
            if total == nil && chunk.body.count < end - start + 1 { break }
        }
        if let t = total, out.count < t { throw RangeDownloadError.incomplete(got: out.count, of: t) }
        try check(out.count)
        return out
    }
}
