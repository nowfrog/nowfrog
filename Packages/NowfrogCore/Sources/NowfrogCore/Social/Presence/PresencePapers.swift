import Foundation

/// One publication as an academic profile lists it (worker/src/presence.ts `Paper`). Missing fields stay nil.
public struct PresencePaper: Codable, Equatable, Hashable, Sendable {
    public var title: String
    public var authors: String?
    /// Journal or conference.
    public var venue: String?
    public var year: Int?
    public var citations: Int?
    /// Bare DOI (10.x/…).
    public var doi: String?
    /// The paper's page at the source.
    public var url: String?

    public init(title: String, authors: String? = nil, venue: String? = nil, year: Int? = nil, citations: Int? = nil,
                doi: String? = nil, url: String? = nil) {
        self.title = title
        self.authors = authors
        self.venue = venue
        self.year = year
        self.citations = citations
        self.doi = doi
        self.url = url
    }

    /// The DOI resolver when there is a DOI, otherwise the source's page (http(s) only).
    public var link: URL? {
        if let doi = doi?.trimmingCharacters(in: .whitespacesAndNewlines), !doi.isEmpty,
           let encoded = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let u = URL(string: "https://doi.org/\(encoded)") {
            return u
        }
        guard let url, let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return u
    }

    /// "Authors (year). Title. Venue. https://doi.org/DOI", leaving out what is missing.
    public var citationText: String {
        var parts: [String] = []
        if let a = authors { parts.append(a + (year.map { " (\($0))." } ?? ".")) }
        else if let y = year { parts.append("(\(y)).") }
        parts.append(title + ".")
        if let v = venue { parts.append(v + ".") }
        if let d = doi?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty { parts.append("https://doi.org/\(d)") }
        return parts.joined(separator: " ")
    }

    /// A Crossref search for the title, to find the DOI of a paper the profile lists without one (or without a link).
    public var doiSearchURL: URL? {
        let q = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nil }
        // only unreserved characters stay as they are, so "&", "+", "=" and "%" in a title cannot split the query
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: "https://search.crossref.org/search/works?q=\(encoded)&from_ui=yes")
    }
}

/// The latest papers list of one academic profile.
public struct PresencePaperList: Codable, Equatable, Sendable {
    public var platform: PresencePlatform
    /// The profile it was read for.
    public var handle: String
    public var takenAt: Date
    /// How many papers the source counts (may be more than listed).
    public var total: Int
    /// False when the source has more papers than were read (Scholar beyond the first 100).
    public var complete: Bool
    public var papers: [PresencePaper]

    public init(platform: PresencePlatform, handle: String, takenAt: Date, total: Int, complete: Bool, papers: [PresencePaper]) {
        self.platform = platform
        self.handle = handle
        self.takenAt = takenAt
        self.total = total
        self.complete = complete
        self.papers = papers
    }

    /// "42", or "100+" when the source has more than were read.
    public var countText: String {
        PresenceFormat.count(Double(total)) + (complete ? "" : "+")
    }

    /// "1 paper" · "1,234 papers" · "100+ papers".
    public var summary: String {
        "\(countText) \(total == 1 && complete ? "paper" : "papers")"
    }

    private enum Keys: String, CodingKey { case platform, handle, takenAt, total, complete, papers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        platform = try c.decode(PresencePlatform.self, forKey: .platform)
        handle = try c.decodeIfPresent(String.self, forKey: .handle) ?? ""
        takenAt = try ISODate.decode(c, .takenAt)
        papers = try c.decodeIfPresent([PresencePaper].self, forKey: .papers) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? papers.count
        complete = try c.decodeIfPresent(Bool.self, forKey: .complete) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(platform, forKey: .platform)
        try c.encode(handle, forKey: .handle)
        try c.encode(ISODate.string(takenAt), forKey: .takenAt)
        try c.encode(total, forKey: .total)
        try c.encode(complete, forKey: .complete)
        try c.encode(papers, forKey: .papers)
    }
}

/// The Worker's `presence/papers` record and the local `Documents/Presence/papers.json`: one list per platform.
public struct PresencePapersRecord: Codable, Equatable, Sendable {
    public var updatedAt: Date?
    public var lists: [PresencePaperList]

    public init(updatedAt: Date? = nil, lists: [PresencePaperList] = []) {
        self.updatedAt = updatedAt
        self.lists = lists
    }

    public func list(_ platform: PresencePlatform) -> PresencePaperList? {
        lists.first { $0.platform == platform }
    }

    /// Replaces the platform's list (fixed platform order).
    public mutating func set(_ list: PresencePaperList) {
        lists.removeAll { $0.platform == list.platform }
        lists.append(list)
        lists.sort { Self.order($0.platform) < Self.order($1.platform) }
    }

    static func order(_ p: PresencePlatform) -> Int {
        PresencePlatform.allCases.firstIndex(of: p) ?? 0
    }

    private enum Keys: String, CodingKey { case updatedAt, lists }

    /// A list of a platform this version does not know is skipped.
    private struct Lenient: Decodable {
        let value: PresencePaperList?
        init(from decoder: Decoder) throws { value = try? PresencePaperList(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if (try? c.decodeNil(forKey: .updatedAt)) ?? true {
            updatedAt = nil
        } else {
            updatedAt = try ISODate.decode(c, .updatedAt)
        }
        lists = (try c.decodeIfPresent([Lenient].self, forKey: .lists) ?? []).compactMap(\.value)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        if let updatedAt { try c.encode(ISODate.string(updatedAt), forKey: .updatedAt) } else { try c.encodeNil(forKey: .updatedAt) }
        try c.encode(lists, forKey: .lists)
    }

    /// The Worker's record merged into this phone's: per platform the later list wins; a list only this phone has
    /// stays when it is newer than the Worker's record (a phone reading not yet reflected there), otherwise the
    /// Worker dropped it on purpose (profile removed or changed).
    public func merged(withRemote remote: PresencePapersRecord) -> PresencePapersRecord {
        var out = PresencePapersRecord(updatedAt: [updatedAt, remote.updatedAt].compactMap { $0 }.max(), lists: [])
        for p in PresencePlatform.allCases {
            let mine = list(p)
            let theirs = remote.list(p)
            switch (mine, theirs) {
            case let (m?, t?): out.set(m.takenAt > t.takenAt ? m : t)
            case let (nil, t?): out.set(t)
            case let (m?, nil):
                if let u = remote.updatedAt, u >= m.takenAt { continue }
                out.set(m)
            case (nil, nil): continue
            }
        }
        return out
    }
}

/// How the Papers screen orders the list.
public enum PresencePaperSort: String, CaseIterable, Sendable, Identifiable {
    case year, citations, title

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .year: return "Year"
        case .citations: return "Citations"
        case .title: return "Title"
        }
    }
}

public enum PresencePapers {
    /// Year: newest first; Citations: most cited first; Title: A–Z. Missing values go last; ties by the other number, then title.
    public static func sorted(_ papers: [PresencePaper], by sort: PresencePaperSort) -> [PresencePaper] {
        func desc(_ a: Int?, _ b: Int?) -> Bool? {
            switch (a, b) {
            case let (x?, y?): return x == y ? nil : x > y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return nil
            }
        }
        func byTitle(_ a: PresencePaper, _ b: PresencePaper) -> Bool {
            a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        return papers.sorted { a, b in
            switch sort {
            case .year: return desc(a.year, b.year) ?? desc(a.citations, b.citations) ?? byTitle(a, b)
            case .citations: return desc(a.citations, b.citations) ?? desc(a.year, b.year) ?? byTitle(a, b)
            case .title: return byTitle(a, b)
            }
        }
    }

    /// Papers whose title, authors or venue contain the query (case and accents ignored).
    public static func filtered(_ papers: [PresencePaper], query: String) -> [PresencePaper] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return papers }
        return papers.filter { p in
            [p.title, p.authors ?? "", p.venue ?? ""].contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// Sum of the listed papers' citations.
    public static func citations(_ papers: [PresencePaper]) -> Int {
        papers.reduce(0) { $0 + ($1.citations ?? 0) }
    }
}

extension ISODate {
    /// A date written by the Worker (milliseconds) or by `JSONEncoder`.
    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> Date {
        if let text = try? c.decode(String.self, forKey: key) {
            guard let d = parse(text) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: c, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            return d
        }
        return try c.decode(Date.self, forKey: key)
    }
}
