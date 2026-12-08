import Foundation

/// Export formats of a playlist and of all playlists (SF `core/export/formats.ts`): pure text, the file is written and
/// shared by the app. Headers are never translated.
public enum MusicExport {
    public enum Format: String, Sendable, CaseIterable { case csv, m3u, json }

    static let bom = "\u{FEFF}"
    private static let maxNameLength = 100

    static func trackUrl(_ t: Track) -> String { "https://music.youtube.com/watch?v=\(t.id)" }

    /// CSV text field: a value Excel/Numbers would read as a formula gets a leading apostrophe, then RFC 4180 quoting.
    public static func csvText(_ value: String) -> String {
        let formula: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]
        // a String treats "\r\n" as one character: look at the first scalar
        let first = value.unicodeScalars.first.map { Character($0) }
        return csvField(first.map { formula.contains($0) } == true ? "'" + value : value)
    }

    private static func csvField(_ value: String) -> String {
        let needs = value.unicodeScalars.contains { $0 == "\"" || $0 == "," || $0 == "\r" || $0 == "\n" }
        return needs ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    /// "3:34", "1:02:05"; nil when unknown (0).
    static func duration(_ sec: Int) -> String? {
        guard sec > 0 else { return nil }
        let h = sec / 3600, m = (sec % 3600) / 60, s = sec % 60
        let ss = s < 10 ? "0\(s)" : "\(s)"
        return h > 0 ? "\(h):\(m < 10 ? "0\(m)" : "\(m)"):\(ss)" : "\(m):\(ss)"
    }

    /// CSV with a UTF-8 BOM (Excel reads the accents), columns Titolo, Artista, Album, Durata (m:ss), CRLF lines.
    public static func csv(_ tracks: [Track]) -> String {
        var lines = ["Titolo,Artista,Album,Durata"]
        for t in tracks {
            let text = [t.title, t.artists.joined(separator: ", "), t.album ?? ""].map(csvText)
            lines.append((text + [duration(t.durationSec) ?? ""]).joined(separator: ","))
        }
        return bom + lines.map { $0 + "\r\n" }.joined()
    }

    private static func oneLine(_ text: String) -> String {
        var out = ""
        var inRun = false
        for u in text.unicodeScalars {
            if u == "\r" || u == "\n" || u == "\t" {
                if !inRun { out += " " }
                inRun = true
            } else {
                out.unicodeScalars.append(u)
                inRun = false
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extended M3U: `#EXTINF:<seconds>,<artists> - <title>` and the YouTube Music link (no audio URL).
    public static func m3u(_ name: String, _ tracks: [Track]) -> String {
        var lines = ["#EXTM3U"]
        for t in tracks {
            let sec = t.durationSec > 0 ? t.durationSec : -1
            let label = t.artists.isEmpty ? t.title : "\(t.artists.joined(separator: ", ")) - \(t.title)"
            lines.append("#EXTINF:\(sec),\(oneLine(label))")
            lines.append(trackUrl(t))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func jsonTrack(_ t: Track) -> JSJSON {
        var o: [(String, JSJSON)] = [("id", .string(t.id)), ("title", .string(t.title)), ("artists", .array(t.artists.map { .string($0) }))]
        if let a = t.album, !a.isEmpty { o.append(("album", .string(a))) }
        o.append(("durationSec", .number(Double(t.durationSec))))
        o.append(("url", .string(trackUrl(t))))
        return .object(o)
    }

    /// `JSON.stringify(new Date())`: UTC with milliseconds.
    static func isoUTC(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }

    /// `spotifrog-playlist` version 1, two-space indentation.
    public static func json(name: String, tracks: [Track], exportedAt: Date = Date()) -> String {
        JSJSON.object([
            ("format", .string("spotifrog-playlist")), ("version", .number(1)), ("name", .string(name)),
            ("exportedAt", .string(isoUTC(exportedAt))), ("tracks", .array(tracks.map(jsonTrack))),
        ]).stringify()
    }

    /// `spotifrog-playlists` version 1 (Settings › Export all playlists): every playlist in the given order (the caller
    /// puts Liked first), tracks as in `json`.
    public static func playlistsJson(_ playlists: [(name: String, tracks: [Track])], exportedAt: Date = Date()) -> String {
        JSJSON.object([
            ("format", .string("spotifrog-playlists")), ("version", .number(1)), ("exportedAt", .string(isoUTC(exportedAt))),
            ("playlists", .array(playlists.map { .object([("name", .string($0.name)), ("tracks", .array($0.tracks.map(jsonTrack)))]) })),
        ]).stringify()
    }

    /// `YYYY-MM-DD` in local time.
    static func localDay(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(c.year ?? 0)-\(two(c.month ?? 0))-\(two(c.day ?? 0))"
    }

    /// `spotifrog-playlists-2026-11-16.json` (local date).
    public static func playlistsFileName(_ d: Date = Date()) -> String { "spotifrog-playlists-\(localDay(d)).json" }

    /// File name of one collection: `/ \ : * ? " < > |` and control characters become `-`, at most 100 characters,
    /// "Playlist" when nothing is left.
    public static func fileName(_ name: String, _ format: Format) -> String {
        let bad: Set<Unicode.Scalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        var safe = String.UnicodeScalarView()
        for u in name.unicodeScalars {
            safe.append(bad.contains(u) || u.value < 0x20 || u.value == 0x7F ? "-" : u)
        }
        // JavaScript slices UTF-16 code units: count them the same way
        let trimmed = String(safe).trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(decoding: Array(trimmed.utf16.prefix(maxNameLength)), as: UTF16.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cut.isEmpty ? "Playlist" : cut).\(format.rawValue)"
    }

    /// The file contents of one collection in the chosen format.
    public static func contents(_ name: String, _ tracks: [Track], _ format: Format, exportedAt: Date = Date()) -> String {
        switch format {
        case .csv: return csv(tracks)
        case .m3u: return m3u(name, tracks)
        case .json: return json(name: name, tracks: tracks, exportedAt: exportedAt)
        }
    }
}
