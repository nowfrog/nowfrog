import Foundation

// The TVfrog (standard edition) data file, `data/app_data.json`, as the native client reads and writes it.
// Formats: research dossier §2. Everything here round-trips: ids keep their JSON type, unknown fields survive.

/// Where a show's metadata comes from. The id prefix is the authority (`mal-`, `kitsu-`, `al-`; none = TVMaze).
public enum ShowSource: String, Codable, Sendable, CaseIterable {
    case tvmaze, jikan, kitsu, anilist

    public var isAnime: Bool { self != .tvmaze }

    /// The label of the "open on …" link, as in the web app.
    public var displayName: String {
        switch self {
        case .tvmaze: return "TVMaze"
        case .jikan: return "MyAnimeList"
        case .kitsu: return "Kitsu"
        case .anilist: return "AniList"
        }
    }

    var prefix: String {
        switch self {
        case .tvmaze: return ""
        case .jikan: return "mal-"
        case .kitsu: return "kitsu-"
        case .anilist: return "al-"
        }
    }
}

/// A show id: a JSON number for TVMaze, a prefixed string for anime. Two ids are the same show when their text is
/// the same (`"4"` and `4`), but each keeps the JSON type it was read with so the web app keeps working.
public enum ShowID: Codable, Sendable, CustomStringConvertible {
    case number(Int)
    case string(String)

    /// The text form, used as the key of `showData` and `watchedEpisodes`.
    public var key: String {
        switch self {
        case .number(let n): return String(n)
        case .string(let s): return s
        }
    }

    public var description: String { key }

    /// Digits become a number (TVMaze); anything else stays a string.
    public init(key: String) {
        if !key.isEmpty, key.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(key) {
            self = .number(n)
        } else {
            self = .string(key)
        }
    }

    public var source: ShowSource {
        let k = key
        for s in [ShowSource.jikan, .kitsu, .anilist] where k.hasPrefix(s.prefix) { return s }
        return .tvmaze
    }

    /// The id inside its source, without the prefix.
    public var sourceID: String { String(key.dropFirst(source.prefix.count)) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int.self) {
            self = .number(n)
        } else {
            self = .string(try c.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        }
    }

    var json: JSONValue {
        switch self {
        case .number(let n): return .int(Int64(n))
        case .string(let s): return .string(s)
        }
    }

    init?(json: JSONValue) {
        switch json {
        case .int(let n): self = .number(Int(n))
        case .double(let d) where d == d.rounded() && abs(d) < 1e15: self = .number(Int(d))
        case .string(let s) where !s.isEmpty: self = .string(s)
        default: return nil
        }
    }
}

extension ShowID: Hashable {
    public static func == (a: ShowID, b: ShowID) -> Bool { a.key == b.key }
    public func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// `"<season>-<episode>"`, integers without padding.
public struct EpisodeKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public var season: Int
    public var number: Int

    public init(season: Int, number: Int) {
        self.season = season
        self.number = number
    }

    public init?(_ key: String) {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let s = Int(parts[0]), let n = Int(parts[1]) else { return nil }
        self.init(season: s, number: n)
    }

    public var key: String { "\(season)-\(number)" }
    public var description: String { key }
    /// `S01E05`
    public var code: String { String(format: "S%02dE%02d", season, number) }

    public static func < (a: EpisodeKey, b: EpisodeKey) -> Bool { (a.season, a.number) < (b.season, b.number) }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let k = EpisodeKey(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad episode key \(s)"))
        }
        self = k
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(key)
    }
}

/// The value of one watched episode: `true`, or a date string. Only the key matters to the web app.
public enum WatchMark: Codable, Equatable, Sendable {
    /// `true`: watched, no date.
    case flag
    /// A date or timestamp, kept exactly as written.
    case stamp(String)
    /// Anything else a client may have written (still counts as watched).
    case other(JSONValue)

    /// Owner decision (2026-12-08): the day-only dates in the file before nowfrog were added at random, so they are
    /// not watch dates. Real dates start the day nowfrog goes live; a day-only date from then on is honoured.
    public static let realDatesSince = "2026-12-08"

    /// When it was watched, if that is really known.
    public var date: Date? {
        guard case .stamp(let s) = self else { return nil }
        return TVDates.watchDate(s)
    }

    public init(from decoder: Decoder) throws {
        let value = try JSONValue(from: decoder)
        self = WatchMark(json: value)
    }

    public func encode(to encoder: Encoder) throws {
        try json.encode(to: encoder)
    }

    init(json: JSONValue) {
        switch json {
        case .bool(true): self = .flag
        case .string(let s): self = .stamp(s)
        default: self = .other(json)
        }
    }

    var json: JSONValue {
        switch self {
        case .flag: return .bool(true)
        case .stamp(let s): return .string(s)
        case .other(let v): return v
        }
    }
}

/// Date helpers shared by the TV code (ISO-8601 timestamps, `YYYY-MM-DD` days).
public enum TVDates {
    nonisolated(unsafe) private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let lock = NSLock()

    /// `2026-12-08T21:14:05Z` (UTC, seconds): what nowfrog writes as a watch date.
    public static func timestamp(_ date: Date) -> String {
        lock.withLock { plain.string(from: date) }
    }

    /// A full ISO-8601 timestamp (with or without fractions, any offset).
    public static func parseTimestamp(_ s: String) -> Date? {
        if let fast = fastTimestamp(s) { return fast }
        return lock.withLock { plain.date(from: s) ?? fractional.date(from: s) }
    }

    /// The usual forms, `YYYY-MM-DDTHH:MM:SS[.fff](Z|±HH:MM)`, read by hand: no formatter and no lock. Next Up,
    /// Calendar, progress and search parse every cached episode's air time (tens of thousands per pass); through the
    /// shared, locked ISO8601DateFormatter a pass took seconds and the main thread queued behind background passes.
    /// Anything else returns nil and goes to the formatter.
    static func fastTimestamp(_ s: String) -> Date? {
        var b: [UInt8] = []
        b.reserveCapacity(32)
        b.append(contentsOf: s.utf8)
        let n = b.count
        guard n >= 20, n <= 40, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54, b[13] == 0x3A, b[16] == 0x3A else { return nil }
        func num(_ from: Int, _ len: Int) -> Int? {
            guard from + len <= n else { return nil }
            var v = 0
            for i in from..<(from + len) {
                let c = b[i]
                guard c >= 0x30, c <= 0x39 else { return nil }
                v = v * 10 + Int(c - 0x30)
            }
            return v
        }
        guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2), let h = num(11, 2), let mi = num(14, 2),
              let se = num(17, 2), (1...12).contains(mo), d >= 1, d <= daysIn(month: mo, year: y), h <= 23, mi <= 59, se <= 59
        else { return nil }
        var i = 19
        var millis = 0
        if b[i] == 0x2E {
            i += 1
            var digits = 0
            while i < n, b[i] >= 0x30, b[i] <= 0x39 {
                if digits < 3 { millis = millis * 10 + Int(b[i] - 0x30) }
                digits += 1
                i += 1
            }
            guard digits > 0 else { return nil }
            for _ in digits..<max(digits, 3) { millis *= 10 }
        }
        guard i < n else { return nil }
        var offset = 0
        switch b[i] {
        case 0x5A:
            i += 1
        case 0x2B, 0x2D:
            let sign = b[i] == 0x2D ? -1 : 1
            guard let oh = num(i + 1, 2), i + 3 < n, b[i + 3] == 0x3A, let om = num(i + 4, 2), oh <= 23, om <= 59 else { return nil }
            offset = sign * (oh * 3600 + om * 60)
            i += 6
        default:
            return nil
        }
        guard i == n else { return nil }
        // Days since 1970-01-01 of a proleptic Gregorian date (H. Hinnant's days_from_civil).
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * ((mo + 9) % 12) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let seconds = days * 86_400 + h * 3600 + mi * 60 + se - offset
        return Date(timeIntervalSince1970: Double(seconds) + Double(millis) / 1000)
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Whether `s` looks like `YYYY-MM-DD`.
    static func isDay(_ s: String) -> Bool {
        let b = Array(s.utf8)
        guard b.count == 10, b[4] == 0x2D, b[7] == 0x2D else { return false }
        return b.enumerated().allSatisfy { i, c in i == 4 || i == 7 || (c >= 0x30 && c <= 0x39) }
    }

    /// The watch date a stored value stands for, or nil (see `WatchMark.realDatesSince`).
    static func watchDate(_ s: String) -> Date? {
        if isDay(s) {
            guard s >= WatchMark.realDatesSince else { return nil }
            return parseTimestamp(s + "T12:00:00Z")
        }
        return parseTimestamp(s)
    }

    /// `YYYY-MM-DD` of `date` in `calendar`'s time zone.
    public static func day(_ date: Date, _ calendar: Calendar) -> String {
        let p = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
    }

    /// Midnight of `YYYY-MM-DD` in `calendar`'s time zone.
    public static func startOfDay(_ day: String, _ calendar: Calendar) -> Date? {
        guard isDay(day) else { return nil }
        let parts = day.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

public struct ShowImage: Codable, Equatable, Sendable {
    public var medium: String?
    public var original: String?

    public init(medium: String?, original: String?) {
        self.medium = medium
        self.original = original
    }

    public var best: String? { [medium, original].compactMap { $0 }.first { !$0.isEmpty } }
    public var large: String? { [original, medium].compactMap { $0 }.first { !$0.isEmpty } }
}

public struct CastMember: Codable, Equatable, Sendable, Identifiable {
    /// Number (TVMaze, AniList, MAL) or string (Kitsu).
    public var personID: JSONValue?
    public var name: String
    public var character: String
    public var image: String?

    public var id: String { "\(name)|\(character)" }

    public init(personID: JSONValue? = nil, name: String, character: String, image: String?) {
        self.personID = personID
        self.name = name
        self.character = character
        self.image = image
    }

    enum CodingKeys: String, CodingKey { case personID = "id", name, character, image }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        personID = try? c.decodeIfPresent(JSONValue.self, forKey: .personID)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        character = (try? c.decodeIfPresent(String.self, forKey: .character)) ?? ""
        image = try? c.decodeIfPresent(String.self, forKey: .image)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(personID ?? .null, forKey: .personID)
        try c.encode(name, forKey: .name)
        try c.encode(character, forKey: .character)
        try c.encode(image, forKey: .image)
    }
}

/// `showData[<id>]`: the copy of a show's metadata the web app keeps in the file (dossier §2.6).
public struct ShowSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var id: ShowID
    public var name: String
    public var image: ShowImage?
    public var genres: [String] = []
    public var premiered: String?
    public var ended: String?
    public var status: String?
    public var runtime: Int?
    public var averageRuntime: Int?
    public var network: String?
    public var country: String?
    public var rating: Double?
    /// HTML from the source.
    public var summary: String?
    public var url: String?
    public var cast: [CastMember] = []
    public var episodeCount: Int?
    public var seasonCount: Int?
    /// `jikan`, `kitsu`, `anilist`; absent for TVMaze.
    public var source: String?
    /// `added_date`: the day the show first entered the file (UTC in the web app).
    public var addedDate: String?
    /// Fields this version does not know, written back untouched.
    public var extra: [String: JSONValue] = [:]

    public init(id: ShowID, name: String) {
        self.id = id
        self.name = name
    }

    public var year: String? { premiered.flatMap { $0.count >= 4 ? String($0.prefix(4)) : nil } }
    /// `averageRuntime || runtime`, as the web app shows it.
    public var runtimeMinutes: Int? { [averageRuntime, runtime].compactMap { $0 }.first { $0 > 0 } }
    public var plainSummary: String { TVHTMLText.plain(summary ?? "") }
    public var showSource: ShowSource { id.source }

    static let knownKeys: Set<String> = ["id", "name", "image", "genres", "premiered", "ended", "status", "runtime",
                                         "averageRuntime", "network", "country", "rating", "summary", "url", "cast",
                                         "episodeCount", "seasonCount", "source", "added_date"]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        let parsedID = (try? c.decodeIfPresent(ShowID.self, forKey: DynamicKey("id"))) ?? nil
        id = parsedID ?? ShowID(key: decoder.codingPath.last?.stringValue ?? "")
        name = c.flexString("name") ?? ""
        image = (try? c.decodeIfPresent(ShowImage.self, forKey: DynamicKey("image"))) ?? nil
        genres = ((try? c.decodeIfPresent([JSONValue].self, forKey: DynamicKey("genres"))) ?? nil)?
            .compactMap { if case .string(let s) = $0 { return s } else { return nil } } ?? []
        premiered = c.flexString("premiered")
        ended = c.flexString("ended")
        status = c.flexString("status")
        runtime = c.flexInt("runtime")
        averageRuntime = c.flexInt("averageRuntime")
        network = c.flexString("network")
        country = c.flexString("country")
        rating = c.flexDouble("rating")
        summary = c.flexString("summary")
        url = c.flexString("url")
        cast = (try? c.decodeIfPresent([CastMember].self, forKey: DynamicKey("cast"))) ?? []
        episodeCount = c.flexInt("episodeCount")
        seasonCount = c.flexInt("seasonCount")
        source = c.flexString("source")
        addedDate = c.flexString("added_date")
        for key in c.allKeys where !Self.knownKeys.contains(key.stringValue) {
            if let v = try? c.decode(JSONValue.self, forKey: key) { extra[key.stringValue] = v }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicKey.self)
        try c.encode(id, forKey: DynamicKey("id"))
        try c.encode(name, forKey: DynamicKey("name"))
        try c.encode(image, forKey: DynamicKey("image"))
        try c.encode(genres, forKey: DynamicKey("genres"))
        try c.encode(premiered, forKey: DynamicKey("premiered"))
        try c.encode(ended, forKey: DynamicKey("ended"))
        try c.encode(status, forKey: DynamicKey("status"))
        try c.encode(runtime, forKey: DynamicKey("runtime"))
        try c.encode(averageRuntime, forKey: DynamicKey("averageRuntime"))
        try c.encode(network, forKey: DynamicKey("network"))
        try c.encode(country, forKey: DynamicKey("country"))
        try c.encode(rating, forKey: DynamicKey("rating"))
        try c.encode(summary, forKey: DynamicKey("summary"))
        try c.encode(url, forKey: DynamicKey("url"))
        try c.encode(cast, forKey: DynamicKey("cast"))
        try c.encode(episodeCount, forKey: DynamicKey("episodeCount"))
        try c.encode(seasonCount, forKey: DynamicKey("seasonCount"))
        try c.encodeIfPresent(source, forKey: DynamicKey("source"))
        try c.encodeIfPresent(addedDate, forKey: DynamicKey("added_date"))
        for (k, v) in extra where !Self.knownKeys.contains(k) { try c.encode(v, forKey: DynamicKey(k)) }
    }
}

struct DynamicKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { stringValue = String(intValue) }
}

extension KeyedDecodingContainer where K == DynamicKey {
    /// Reads whatever JSON is there; type mismatches become nil instead of failing the whole file.
    func json(_ key: String) -> JSONValue? {
        (try? decodeIfPresent(JSONValue.self, forKey: DynamicKey(key))) ?? nil
    }

    func flexString(_ key: String) -> String? {
        switch json(key) {
        case .string(let s)?: return s
        case .int(let i)?: return String(i)
        case .double(let d)?: return String(d)
        default: return nil
        }
    }

    func flexInt(_ key: String) -> Int? {
        switch json(key) {
        case .int(let i)?: return Int(i)
        case .double(let d)? where d.isFinite: return Int(d)
        case .string(let s)?: return Int(s)
        default: return nil
        }
    }

    func flexDouble(_ key: String) -> Double? {
        switch json(key) {
        case .int(let i)?: return Double(i)
        case .double(let d)? where d.isFinite: return d
        case .string(let s)?: return Double(s)
        default: return nil
        }
    }
}

public enum TVDocumentError: Error, Equatable {
    case notAnObject
}

/// The whole data file. `listOrder` is the order of `userLists` in the file (JSON objects are ordered there, and
/// lists beyond the four special ones are shown in that order).
public struct TVDocument: Codable, Equatable, Sendable {
    public var lists: [String: [ShowID]] = [:]
    public var listOrder: [String] = []
    public var followed: [ShowID] = []
    /// show key → episode key → mark
    public var watched: [String: [String: WatchMark]] = [:]
    public var shows: [String: ShowSnapshot] = [:]
    /// `showData` entries that are not objects: kept so they are never dropped.
    public var unreadableShows: [String: JSONValue] = [:]
    /// Top-level keys this version does not know.
    public var extra: [String: JSONValue] = [:]

    public init() {}

    /// The lists the web app treats specially, in its nav order.
    public static let specialLists = ["Favourites", "Watchlist", "Seen", "To Finish"]
    /// Lists that cannot be deleted from nowfrog (the web app only protected the first two; deleting Seen
    /// hid the screenshots and emptied the stats).
    public static let protectedLists: Set<String> = ["Favourites", "Watchlist", "Seen"]

    static let knownKeys: Set<String> = ["userLists", "followedShows", "watchedEpisodes", "showData", mirrorOrderKey]
    static let mirrorOrderKey = "nowfrogListOrder"

    // MARK: Reading

    /// Reads the file as the server returns it (list order taken from the bytes).
    public static func decode(_ data: Data) throws -> TVDocument {
        guard let first = data.first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }), first == UInt8(ascii: "{") else {
            throw TVDocumentError.notAnObject
        }
        var doc = try JSONFileStore.makeDecoder().decode(TVDocument.self, from: data)
        let order = JSONKeyOrder.keys(of: "userLists", in: data).filter { doc.lists[$0] != nil }
        var seen = Set<String>()
        doc.listOrder = (order + doc.lists.keys.sorted()).filter { seen.insert($0).inserted }
        return doc
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        if case .object(let raw)? = c.json("userLists") {
            for (name, value) in raw {
                if case .array(let items) = value { lists[name] = items.compactMap(ShowID.init(json:)) } else { lists[name] = [] }
            }
        }
        if case .array(let raw)? = c.json("followedShows") {
            var seen = Set<ShowID>()
            followed = raw.compactMap(ShowID.init(json:)).filter { seen.insert($0).inserted }
        }
        if case .object(let raw)? = c.json("watchedEpisodes") {
            for (show, value) in raw {
                switch value {
                case .object(let marks):
                    watched[show] = marks.mapValues(WatchMark.init(json:))
                case .array(let keys):
                    // Legacy format: an array of "s-e" keys (the web app migrates it on read).
                    var marks: [String: WatchMark] = [:]
                    for case .string(let k) in keys { marks[k] = .flag }
                    watched[show] = marks
                default:
                    break
                }
            }
        }
        if let showsContainer = try? c.nestedContainer(keyedBy: DynamicKey.self, forKey: DynamicKey("showData")) {
            for key in showsContainer.allKeys {
                if let s = try? showsContainer.decode(ShowSnapshot.self, forKey: key) {
                    shows[key.stringValue] = s
                } else if let raw = try? showsContainer.decode(JSONValue.self, forKey: key) {
                    unreadableShows[key.stringValue] = raw
                }
            }
        }
        if let order = try? c.decodeIfPresent([String].self, forKey: DynamicKey(Self.mirrorOrderKey)) {
            listOrder = order.filter { lists[$0] != nil }
        }
        let missing = lists.keys.filter { !listOrder.contains($0) }.sorted()
        listOrder += missing
        for key in c.allKeys where !Self.knownKeys.contains(key.stringValue) {
            if let v = try? c.decode(JSONValue.self, forKey: key) { extra[key.stringValue] = v }
        }
    }

    // MARK: Writing

    /// The mirror's form (with the list order).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicKey.self)
        try c.encode(lists.mapValues { $0.map(\.json) }, forKey: DynamicKey("userLists"))
        try c.encode(listOrder, forKey: DynamicKey(Self.mirrorOrderKey))
        try c.encode(followed, forKey: DynamicKey("followedShows"))
        try c.encode(watched.mapValues { $0.mapValues(\.json) }, forKey: DynamicKey("watchedEpisodes"))
        var showData: [String: JSONValue] = unreadableShows
        for (k, s) in shows { showData[k] = try Self.json(of: s) }
        try c.encode(showData, forKey: DynamicKey("showData"))
        for (k, v) in extra where !Self.knownKeys.contains(k) { try c.encode(v, forKey: DynamicKey(k)) }
    }

    /// The file as the server stores it: same keys as the web app writes, lists in their order.
    public func serverJSON() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var out = Data("{\"userLists\":{".utf8)
        for (i, name) in listOrder.filter({ lists[$0] != nil }).enumerated() {
            if i > 0 { out.append(UInt8(ascii: ",")) }
            out.append(try e.encode(name))
            out.append(UInt8(ascii: ":"))
            out.append(try e.encode(lists[name]!))
        }
        out.append(Data("},\"followedShows\":".utf8))
        out.append(try e.encode(followed))
        out.append(Data(",\"watchedEpisodes\":".utf8))
        out.append(try e.encode(watched.mapValues { $0.mapValues(\.json) }))
        out.append(Data(",\"showData\":".utf8))
        var showData: [String: JSONValue] = unreadableShows
        for (k, s) in shows { showData[k] = try Self.json(of: s) }
        out.append(try e.encode(showData))
        for k in extra.keys.sorted() where !Self.knownKeys.contains(k) {
            out.append(UInt8(ascii: ","))
            out.append(try e.encode(k))
            out.append(UInt8(ascii: ":"))
            out.append(try e.encode(extra[k]!))
        }
        out.append(UInt8(ascii: "}"))
        return out
    }

    static func json(of show: ShowSnapshot) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(show))
    }

    // MARK: Queries

    /// Nothing at all: what a failed or wiped load looks like.
    public var isEmpty: Bool { lists.isEmpty && followed.isEmpty && watched.isEmpty && shows.isEmpty }

    /// Favourites, Watchlist, Seen, To Finish (when present), then the others in file order.
    public var displayListNames: [String] {
        Self.specialLists.filter { lists[$0] != nil } + listOrder.filter { !Self.specialLists.contains($0) && lists[$0] != nil }
    }

    public func show(_ id: ShowID) -> ShowSnapshot? { shows[id.key] }

    public func isFollowed(_ id: ShowID) -> Bool { followed.contains(id) }

    /// The lists containing the show, in display order.
    public func lists(containing id: ShowID) -> [String] {
        displayListNames.filter { lists[$0]?.contains(id) == true }
    }

    public func marks(_ id: ShowID) -> [String: WatchMark] { watched[id.key] ?? [:] }

    /// Watched episode keys, by season then episode.
    public func watchedKeys(_ id: ShowID) -> [String] {
        marks(id).keys.sorted { a, b in
            switch (EpisodeKey(a), EpisodeKey(b)) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a < b
            }
        }
    }

    public func watchedSet(_ id: ShowID) -> Set<EpisodeKey> { Set(marks(id).keys.compactMap(EpisodeKey.init)) }

    public func isWatched(_ id: ShowID, _ key: EpisodeKey) -> Bool { marks(id)[key.key] != nil }

    /// `showData` entries in no list, not followed and with nothing watched (the web app never pruned them).
    public var orphanShowKeys: [String] {
        let listed = Set(lists.values.flatMap { $0 }.map(\.key))
        let followedKeys = Set(followed.map(\.key))
        return shows.keys.filter { !listed.contains($0) && !followedKeys.contains($0) && (watched[$0]?.isEmpty ?? true) }.sorted()
    }
}

/// HTML from the metadata sources as plain text (the web app showed it as HTML).
public enum TVHTMLText {
    public static func plain(_ html: String) -> String {
        var s = html
        for tag in ["<br>", "<br/>", "<br />", "</p>"] { s = s.replacingOccurrences(of: tag, with: "\n", options: .caseInsensitive) }
        var out = ""
        var inTag = false
        for ch in s {
            if ch == "<" { inTag = true; continue }
            if ch == ">" && inTag { inTag = false; continue }
            if !inTag { out.append(ch) }
        }
        out = decodeEntities(out)
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var result: [String] = []
        for line in lines where !(line.isEmpty && (result.last?.isEmpty ?? true)) { result.append(line) }
        return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "#39": "'", "mdash": "—",
                     "ndash": "–", "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“"]
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(10).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                if let r = named[name] {
                    out += r
                    i = s.index(after: semi)
                    continue
                }
                if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let code = digits.hasPrefix("x") || digits.hasPrefix("X") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    if let code, let scalar = Unicode.Scalar(code) {
                        out.unicodeScalars.append(scalar)
                        i = s.index(after: semi)
                        continue
                    }
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }
}
