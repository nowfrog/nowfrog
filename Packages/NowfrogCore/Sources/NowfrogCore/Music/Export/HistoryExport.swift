import Foundation

/// One listen in the history export (SF `HistoryRow`, `stats/queries.ts`).
public struct ListenExportRow: Equatable, Sendable {
    public var id: Int64
    /// ms since 1970.
    public var startedAt: Int64
    public var title: String
    public var artists: [String]
    public var album: String?
    public var listenedSec: Double
    public var counted: Bool
    public var skipped: Bool
    public var contextType: String?

    public init(id: Int64, startedAt: Int64, title: String, artists: [String], album: String? = nil, listenedSec: Double,
                counted: Bool, skipped: Bool, contextType: String? = nil) {
        self.id = id; self.startedAt = startedAt; self.title = title; self.artists = artists; self.album = album
        self.listenedSec = listenedSec; self.counted = counted; self.skipped = skipped; self.contextType = contextType
    }
}

/// Listening history export, CSV and JSON (SF `core/export/history.ts`): pure; the app writes and shares the file.
public enum HistoryExport {
    public enum Format: String, Sendable { case csv, json }

    public static let pageSize = 5000
    /// Fixed CSV header, never translated.
    static let csvHeader = "Data,Titolo,Artisti,Album,Secondi ascoltati,Contato,Saltato,Contesto"

    /// Offset from UTC of this device's time zone at an instant (ms).
    public static let localOffsetMs: @Sendable (Int64) -> Int64 = { ms in
        Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1000))) * 1000
    }

    private static func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    /// Local date and time with the offset, e.g. `2026-11-17T14:32:05+01:00`.
    public static func localIso(_ ms: Int64, offsetMs: Int64) -> String {
        let secs = Int64((Double(ms) / 1000).rounded(.down)) + offsetMs / 1000
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: Double(secs)))
        let minutes = Int((Double(abs(offsetMs)) / 60_000).rounded())
        let sign = offsetMs < 0 ? "-" : "+"
        let year = String(format: "%04d", c.year ?? 0)
        return "\(year)-\(two(c.month ?? 0))-\(two(c.day ?? 0))T\(two(c.hour ?? 0)):\(two(c.minute ?? 0)):\(two(c.second ?? 0))"
            + "\(sign)\(two(minutes / 60)):\(two(minutes % 60))"
    }

    /// CSV with a UTF-8 BOM and CRLF lines; every text field goes through the formula guard (`csvText`).
    public static func csv(_ rows: [ListenExportRow], offsetAt: (Int64) -> Int64 = localOffsetMs) -> String {
        var lines = [csvHeader]
        for r in rows {
            lines.append([
                localIso(r.startedAt, offsetMs: offsetAt(r.startedAt)),
                MusicExport.csvText(r.title),
                MusicExport.csvText(r.artists.joined(separator: ", ")),
                MusicExport.csvText(r.album ?? ""),
                String(Int64(r.listenedSec.rounded(.toNearestOrAwayFromZero))),
                r.counted ? "1" : "0",
                r.skipped ? "1" : "0",
                MusicExport.csvText(r.contextType ?? ""),
            ].joined(separator: ","))
        }
        return MusicExport.bom + lines.map { $0 + "\r\n" }.joined()
    }

    /// `spotifrog-history` version 1, two-space indentation; `album` and `context` are left out when missing.
    public static func json(_ rows: [ListenExportRow], exportedAt: Date, offsetAt: (Int64) -> Int64 = localOffsetMs) -> String {
        let plays: [JSJSON] = rows.map { r in
            var o: [(String, JSJSON)] = [("playedAt", .string(localIso(r.startedAt, offsetMs: offsetAt(r.startedAt)))),
                                         ("title", .string(r.title)), ("artists", .array(r.artists.map { .string($0) }))]
            if let a = r.album, !a.isEmpty { o.append(("album", .string(a))) }
            o.append(("listenedSec", .number(r.listenedSec)))
            o.append(("counted", .bool(r.counted)))
            o.append(("skipped", .bool(r.skipped)))
            if let c = r.contextType, !c.isEmpty { o.append(("context", .string(c))) }
            return .object(o)
        }
        return JSJSON.object([
            ("format", .string("spotifrog-history")), ("version", .number(1)),
            ("exportedAt", .string(MusicExport.isoUTC(exportedAt))), ("plays", .array(plays)),
        ]).stringify()
    }

    /// `spotifrog-ascolti-2026-11-17.csv` (local date; the Italian name is Spotifrog's, kept in every language).
    public static func fileName(_ format: Format, _ d: Date) -> String { "spotifrog-ascolti-\(MusicExport.localDay(d)).\(format.rawValue)" }

    /// Reads the whole history in pages of 5000 rows (by id) and writes it in the chosen format.
    public static func export(page: (Int64, Int) async throws -> [ListenExportRow], format: Format,
                              now: Date) async throws -> (fileName: String, contents: String) {
        var rows: [ListenExportRow] = []
        var afterId: Int64 = 0
        while true {
            let p = try await page(afterId, pageSize)
            rows.append(contentsOf: p)
            guard p.count >= pageSize, let last = p.last else { break }
            afterId = last.id
        }
        return (fileName(format, now), format == .csv ? csv(rows) : json(rows, exportedAt: now))
    }
}
