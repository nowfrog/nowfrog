import Foundation

extension ActivityKind {
    /// A daily measurement (Presence: one event per platform per snapshot, value = its headline number). Automatic
    /// (the Worker's cron, the phone's background readings, a first sync): logged as `.sync`, never counted.
    public static let measured = ActivityKind(rawValue: "measured")
    /// Presence › Take Snapshot Now: the user's action, one per tap (value = profiles read).
    public static let snapshotTaken = ActivityKind(rawValue: "snapshotTaken")
}

/// The platforms the nowfrog Worker reads every day (worker/src/presence.ts).
public enum PresencePlatform: String, CaseIterable, Codable, Sendable, CodingKeyRepresentable, Identifiable {
    case youtube, scopus, linkedin, tiktok, instagram, scholar

    public var id: String { rawValue }

    public struct Metric: Equatable, Sendable, Identifiable {
        public let key: String
        public let label: String
        public var id: String { key }
    }

    public var name: String {
        switch self {
        case .youtube: return "YouTube"
        case .scopus: return "Scopus"
        case .linkedin: return "LinkedIn"
        case .tiktok: return "TikTok"
        case .instagram: return "Instagram"
        case .scholar: return "Google Scholar"
        }
    }

    /// What the owner types in Settings.
    public var handlePrompt: String {
        switch self {
        case .youtube: return "@handle or channel ID (UC…)"
        case .scopus: return "Scopus Author ID"
        case .linkedin: return "Profile name (linkedin.com/in/…)"
        case .tiktok: return "@username"
        case .instagram: return "@username"
        case .scholar: return "Scholar user ID or profile link"
        }
    }

    /// Official API or public page read (accepted as fragile).
    public var isOfficialAPI: Bool { self == .youtube || self == .scopus }

    /// Academic profiles: a papers list besides the numbers.
    public var isAcademic: Bool { self == .scopus || self == .scholar }

    /// Everything the source can give, headline first.
    public var metrics: [Metric] {
        func m(_ k: String, _ l: String) -> Metric { Metric(key: k, label: l) }
        switch self {
        case .youtube: return [m("subscribers", "Subscribers"), m("views", "Views"), m("videos", "Videos")]
        case .scopus: return [m("citations", "Citations"), m("documents", "Papers"), m("hIndex", "h-index"),
                              m("citedBy", "Cited by"), m("coauthors", "Co-authors")]
        case .linkedin: return [m("followers", "Followers"), m("connections", "Connections")]
        case .tiktok: return [m("followers", "Followers"), m("likes", "Likes"), m("videos", "Videos"), m("following", "Following")]
        case .instagram: return [m("followers", "Followers"), m("posts", "Posts"), m("following", "Following")]
        case .scholar: return [m("citations", "Citations"), m("publications", "Papers"), m("hIndex", "h-index"), m("i10Index", "i10-index"),
                               m("citations5y", "Citations (5y)"), m("hIndex5y", "h-index (5y)"), m("i10Index5y", "i10-index (5y)")]
        }
    }

    public func metric(_ key: String) -> Metric? { metrics.first { $0.key == key } }

    /// The handle as stored: the bare id of a pasted Scholar (`user=`) or Scopus (`authorId=`) link, the profile name
    /// of a pasted LinkedIn (`linkedin.com/in/<name>?utm_…`) or TikTok (`tiktok.com/@<name>`) link, others trimmed.
    /// The Worker normalises the same way (worker/src/presence.ts `normalizeHandle`).
    public func normalizedHandle(_ handle: String) -> String {
        let h = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        let param: String
        switch self {
        case .scholar: param = "user"
        case .scopus: param = "authorId"
        case .linkedin: return Self.pathName(h, after: #"linkedin\.com/in/"#)
        case .tiktok: return Self.pathName(h, after: #"tiktok\.com/@"#)
        default: return h
        }
        guard let r = h.range(of: "[?&]\(param)=([^&#\\s]+)", options: .regularExpression) else { return h }
        let value = String(h[r].drop(while: { $0 != "=" }).dropFirst())
        return value.removingPercentEncoding ?? value
    }

    /// The path segment after `prefix` (a regular expression) in a pasted link, else the handle as given.
    private static func pathName(_ h: String, after prefix: String) -> String {
        guard let r = h.range(of: prefix + #"[^/?#\s]+"#, options: [.regularExpression, .caseInsensitive]),
              let p = h.range(of: prefix, options: [.regularExpression, .caseInsensitive], range: r) else { return h }
        return String(h[p.upperBound..<r.upperBound])
    }

    /// The owner's public profile, for "Open profile".
    public func profileURL(handle: String) -> URL? {
        let h = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty else { return nil }
        let bare = h.hasPrefix("@") ? String(h.dropFirst()) : h
        let e = PathEncoding.encodeSegments(bare)
        switch self {
        case .youtube:
            if bare.hasPrefix("UC") && bare.count == 24 { return URL(string: "https://www.youtube.com/channel/\(e)") }
            return URL(string: "https://www.youtube.com/@\(e)")
        case .scopus: return URL(string: "https://www.scopus.com/authid/detail.uri?authorId=\(e)")
        case .linkedin: return URL(string: "https://www.linkedin.com/in/\(e)/")
        case .tiktok: return URL(string: "https://www.tiktok.com/@\(e)")
        case .instagram: return URL(string: "https://www.instagram.com/\(e)/")
        case .scholar: return URL(string: "https://scholar.google.com/citations?user=\(e)")
        }
    }
}

public struct PresenceReading: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Numbers read.
        case ok
        /// Tried and failed (fragile page, missing API key…): `error` says why.
        case unavailable
        /// No handle set for this platform.
        case skipped
    }

    public var platform: PresencePlatform
    public var status: Status
    public var metrics: [String: Double]
    public var error: String?
    /// "phone": measured by the app and posted to the Worker (Scopus on the university network, Scholar); nil: the Worker's.
    public var source: String?

    public init(platform: PresencePlatform, status: Status, metrics: [String: Double], error: String? = nil, source: String? = nil) {
        self.platform = platform
        self.status = status
        self.metrics = metrics
        self.error = error
        self.source = source
    }

    public var isFromPhone: Bool { source == "phone" }

    /// The first metric of the platform's list that this reading has.
    public var headline: (metric: PresencePlatform.Metric, value: Double)? {
        for m in platform.metrics { if let v = metrics[m.key] { return (m, v) } }
        return nil
    }
}

/// One day's measurements. `date` is the Worker's UTC day (YYYY-MM-DD).
public struct PresenceSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var date: String
    public var takenAt: Date
    public var readings: [PresenceReading]

    public var id: String { date }

    public init(date: String, takenAt: Date, readings: [PresenceReading]) {
        self.date = date
        self.takenAt = takenAt
        self.readings = readings
    }

    public func reading(_ platform: PresencePlatform) -> PresenceReading? {
        readings.first { $0.platform == platform }
    }

    private enum Keys: String, CodingKey { case date, takenAt, readings }

    /// A reading of a platform this version does not know is skipped, not fatal.
    private struct Lenient: Decodable {
        let value: PresenceReading?
        init(from decoder: Decoder) throws { value = try? PresenceReading(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        date = try c.decode(String.self, forKey: .date)
        // The Worker writes milliseconds; JSONDecoder's .iso8601 refuses them.
        if let text = try? c.decode(String.self, forKey: .takenAt) {
            guard let d = ISODate.parse(text) else {
                throw DecodingError.dataCorruptedError(forKey: .takenAt, in: c, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            takenAt = d
        } else {
            takenAt = try c.decode(Date.self, forKey: .takenAt)
        }
        readings = (try c.decodeIfPresent([Lenient].self, forKey: .readings) ?? []).compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(date, forKey: .date)
        try c.encode(ISODate.string(takenAt), forKey: .takenAt)
        try c.encode(readings, forKey: .readings)
    }
}

/// The owner's handle per platform: `Documents/Presence/settings.json` (backed up with Documents).
public struct PresenceSettings: Codable, Equatable, Sendable {
    public var handles: [PresencePlatform: String]

    public init(handles: [PresencePlatform: String] = [:]) {
        self.handles = handles
    }

    /// Trimmed, pasted Scholar/Scopus links reduced to the id, empty ones removed.
    public func cleaned() -> PresenceSettings {
        var out: [PresencePlatform: String] = [:]
        for (k, v) in handles {
            let t = k.normalizedHandle(v)
            if !t.isEmpty { out[k] = t }
        }
        return PresenceSettings(handles: out)
    }
}

/// `YYYY-MM-DD` days in UTC, as the Worker names its snapshots.
public enum PresenceDay {
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    public static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, day.count == 10 else { return nil }
        return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func string(_ date: Date) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// ISO 8601 with or without fractional seconds, in UTC when written.
public enum ISODate {
    public static func parse(_ text: String) -> Date? {
        FeedDates.parse(text)
    }

    /// `2026-12-08T05:00:00.123Z` (milliseconds, like the Worker).
    public static func string(_ date: Date) -> String {
        let whole = date.timeIntervalSince1970.rounded(.down)
        var ms = Int(((date.timeIntervalSince1970 - whole) * 1000).rounded())
        var base = Date(timeIntervalSince1970: whole)
        if ms >= 1000 { ms -= 1000; base = base.addingTimeInterval(1) }
        let c = PresenceDay.utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: base)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0, ms)
    }
}

public enum PresenceFormat {
    /// 1234 → "1,234"; 12.5 → "12.5".
    public static func count(_ v: Double) -> String {
        if v.rounded() == v, abs(v) < 1e15 {
            let n = Int64(v)
            let digits = String(n.magnitude)
            var out = ""
            for (i, ch) in digits.enumerated() {
                if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
                out.append(ch)
            }
            return (n < 0 ? "-" : "") + out
        }
        return String(format: "%.1f", v)
    }

    /// +12 / −3 / 0.
    public static func delta(_ v: Double) -> String {
        if v > 0 { return "+" + count(v) }
        if v < 0 { return "−" + count(-v) }
        return "0"
    }
}
