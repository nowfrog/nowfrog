import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LrclibResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String], body: Data) { self.status = status; self.headers = headers; self.body = body }
    var ok: Bool { (200..<300).contains(status) }
    func header(_ name: String) -> String? { headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value }
}

public enum LrclibError: Error, Equatable, Sendable, DownloadFailureClassifying {
    case timeout
    case busy(Int)
    public var downloadFailureKind: FailureKind { .interrupted }
}

/// LRCLIB client (SF `platform/lrclib.ts`): /api/get, then /api/search on 404; 429/503 wait Retry-After (capped 10 s)
/// and retry once, then throw; 12 s timeout per request; one request at a time. Resolves (also with `none`) only on
/// a valid answer, so the caller never caches an unreliable result.
public actor LrclibClient {
    /// Generic User-Agent LRCLIB asks for: no personal data.
    public static let userAgent = "nowfrog/1.0 (personal music player)"
    static let baseURL = "https://lrclib.net/api"
    static let defaultRetrySec = 2.0
    static let maxRetrySec = 10.0

    public typealias Fetch = @Sendable (URLRequest) async throws -> LrclibResponse
    private let fetch: Fetch
    private let sleep: @Sendable (Int) async -> Void
    private let timeoutMs: Int
    private var tail: Task<Void, Never>?

    public init(fetch: Fetch? = nil, sleep: (@Sendable (Int) async -> Void)? = nil, timeoutMs: Int = 12_000) {
        self.fetch = fetch ?? { req in
            let (data, response) = try await URLSession.shared.data(for: req)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] { headers["\(k)"] = "\(v)" }
            return LrclibResponse(status: http?.statusCode ?? 0, headers: headers, body: data)
        }
        self.sleep = sleep ?? { ms in try? await Task.sleep(for: .milliseconds(ms)) }
        self.timeoutMs = timeoutMs
    }

    /// Each call waits for the previous one (succeeded or not).
    public func fetchLyrics(_ track: Track, durationSec: Double) async throws -> Lyrics {
        let prev = tail
        let run = Task { () async throws -> Lyrics in
            await prev?.value
            return try await self.lookup(track, durationSec)
        }
        tail = Task { _ = try? await run.value }
        return try await run.value
    }

    private func retryAfterMs(_ r: LrclibResponse) -> Int {
        let n = Double(r.header("Retry-After")?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        let sec = n.isFinite && n > 0 ? n : Self.defaultRetrySec
        return Int(min(sec, Self.maxRetrySec) * 1000)
    }

    private func doFetch(_ req: URLRequest) async throws -> LrclibResponse {
        let fetch = self.fetch, ms = timeoutMs
        return try await withThrowingTaskGroup(of: LrclibResponse.self) { g in
            g.addTask { try await fetch(req) }
            g.addTask {
                try await Task.sleep(for: .milliseconds(ms))
                throw LrclibError.timeout
            }
            defer { g.cancelAll() }
            guard let first = try await g.next() else { throw LrclibError.timeout }
            return first
        }
    }

    private func request(_ url: URL) async throws -> LrclibResponse {
        var req = URLRequest(url: url)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        var res = try await doFetch(req)
        if res.status == 429 || res.status == 503 {
            await sleep(retryAfterMs(res))
            res = try await doFetch(req)
            if res.status == 429 || res.status == 503 { throw LrclibError.busy(res.status) }
        }
        return res
    }

    private func url(_ path: String, _ items: [URLQueryItem]) -> URL {
        var c = URLComponents(string: "\(Self.baseURL)/\(path)")!
        c.queryItems = items
        return c.url!
    }

    private struct Lossy: Decodable {
        let record: LrclibRecord?
        init(from decoder: Decoder) throws { record = try? LrclibRecord(from: decoder) }
    }

    private func lookup(_ track: Track, _ durationSec: Double) async throws -> Lyrics {
        let artist = track.artists.first ?? ""
        var items = [URLQueryItem(name: "track_name", value: track.title), URLQueryItem(name: "artist_name", value: artist)]
        if durationSec > 0 { items.append(URLQueryItem(name: "duration", value: String(Int((durationSec + 0.5).rounded(.down))))) }
        let got = try await request(url("get", items))
        if got.ok {
            let record = try? JSONDecoder().decode(LrclibRecord.self, from: got.body)
            return LyricsMatch.pick(record.map { [$0] } ?? [], durationSec: durationSec)
        }
        if got.status != 404 { return .none }
        let found = try await request(url("search", Array(items.prefix(2))))
        guard found.ok else { return .none }
        let list = (try? JSONDecoder().decode([Lossy].self, from: found.body))?.compactMap(\.record) ?? []
        return LyricsMatch.pick(list, durationSec: durationSec)
    }
}
