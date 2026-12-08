import Foundation

public enum GameStatus: String, CaseIterable, Codable, Sendable {
    case backlog, playing, completed

    public var label: String {
        switch self {
        case .backlog: return "Backlog"
        case .playing: return "Playing"
        case .completed: return "Completed"
        }
    }
}

/// HalfFrog's "How Long To Beat" hours (really IGDB's time to beat): expected durations, not time played.
public struct GamePlaytime: Equatable, Sendable {
    public var story: Int?
    public var storySides: Int?
    public var completionist: Int?

    public init(story: Int?, storySides: Int?, completionist: Int?) {
        self.story = story
        self.storySides = storySides
        self.completionist = completionist
    }

    public var isEmpty: Bool { (story ?? 0) == 0 && (storySides ?? 0) == 0 && (completionist ?? 0) == 0 }
}

/// One HalfFrog game, kept as the raw JSON object the server stores so that fields this app does not know
/// (e.g. `completedDateEstimated`, `format`, anything added later) survive every edit (dossier bug 8.7).
public struct GameRecord: Codable, Equatable, Sendable, Identifiable {
    public var raw: [String: JSONValue]

    public init(raw: [String: JSONValue]) {
        self.raw = raw
    }

    public init(from decoder: Decoder) throws {
        raw = try decoder.singleValueContainer().decode([String: JSONValue].self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }

    /// The record the web form creates for a new game (`app.js` saveGame).
    public static func new(id: String, title: String, nowMs: Int64, today: String) -> GameRecord {
        GameRecord(raw: [
            "id": .string(id), "igdbId": .null, "title": .string(title), "platform": .string(""),
            "releaseYear": .int(0), "developer": .string(""), "publisher": .string(""), "genres": .array([]),
            "status": .string(GameStatus.backlog.rawValue), "format": .string(""), "rating": .int(0),
            "playtime": .null, "summary": .string(""), "notes": .string(""), "coverUrl": .string(""),
            "cover": .string(""), "saveFile": .string(""), "favorite": .bool(false), "hidden": .bool(false),
            "tags": .array([]), "releaseDate": .string(""), "addedDate": .string(today), "startedDate": .string(""),
            "completedDate": .string(""), "_added": .int(nowMs), "_ts": .int(nowMs),
        ])
    }

    // MARK: Reading helpers

    func string(_ key: String) -> String {
        switch raw[key] {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        default: return ""
        }
    }

    func double(_ key: String) -> Double? {
        switch raw[key] {
        case .int(let i): return Double(i)
        case .double(let d): return d.isFinite ? d : nil
        case .string(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    func int64(_ key: String) -> Int64? {
        guard let d = double(key), d.isFinite, abs(d) < 9.0e18 else { return nil }
        return Int64(d)
    }

    func bool(_ key: String) -> Bool {
        switch raw[key] {
        case .bool(let b): return b
        case .int(let i): return i != 0
        case .string(let s): return s == "true" || s == "1"
        default: return false
        }
    }

    func strings(_ key: String) -> [String] {
        guard case .array(let items) = raw[key] else { return [] }
        return items.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
    }

    static func number(_ value: Double) -> JSONValue {
        if value.rounded() == value, abs(value) < 9.0e15 { return .int(Int64(value)) }
        return .double(value)
    }

    // MARK: Fields

    public var id: String { string("id") }

    public var title: String {
        get { string("title") }
        set { raw["title"] = .string(newValue) }
    }

    public var platform: String {
        get { string("platform") }
        set { raw["platform"] = .string(newValue) }
    }

    /// Unknown values (e.g. a future "wishlist") read as backlog but are written back unchanged unless edited.
    public var status: GameStatus {
        get { GameStatus(rawValue: string("status")) ?? .backlog }
        set { raw["status"] = .string(newValue.rawValue) }
    }

    /// 0…10 in half steps; 0 means unrated.
    public var rating: Double {
        get { double("rating") ?? 0 }
        set { raw["rating"] = Self.number(min(10, max(0, newValue))) }
    }

    public var igdbId: Int? {
        get { int64("igdbId").map { Int($0) } }
        set { raw["igdbId"] = newValue.map { .int(Int64($0)) } ?? .null }
    }

    public var releaseYear: Int {
        get { Int(int64("releaseYear") ?? 0) }
        set { raw["releaseYear"] = .int(Int64(newValue)) }
    }

    public var releaseDate: String {
        get { string("releaseDate") }
        set { raw["releaseDate"] = .string(newValue) }
    }

    public var addedDate: String {
        get { string("addedDate") }
        set { raw["addedDate"] = .string(newValue) }
    }

    public var startedDate: String {
        get { string("startedDate") }
        set { raw["startedDate"] = .string(newValue) }
    }

    public var completedDate: String {
        get { string("completedDate") }
        set { raw["completedDate"] = .string(newValue) }
    }

    /// Set on games whose completion date is remembered only to the month (imported from the old iOS app).
    public var completedDateEstimated: Bool {
        get { bool("completedDateEstimated") }
        set {
            // Absent on most records: only write the key when it carries information or was already there.
            if newValue || raw["completedDateEstimated"] != nil { raw["completedDateEstimated"] = .bool(newValue) }
        }
    }

    public var developer: String {
        get { string("developer") }
        set { raw["developer"] = .string(newValue) }
    }

    public var publisher: String {
        get { string("publisher") }
        set { raw["publisher"] = .string(newValue) }
    }

    public var genres: [String] {
        get { strings("genres") }
        set { raw["genres"] = .array(newValue.map { .string($0) }) }
    }

    public var format: String {
        get { string("format") }
        set { raw["format"] = .string(newValue) }
    }

    public var playtime: GamePlaytime? {
        get {
            guard case .object(let o) = raw["playtime"] else { return nil }
            func hours(_ k: String) -> Int? {
                switch o[k] {
                case .int(let i): return Int(i)
                case .double(let d): return d.isFinite ? Int(d.rounded()) : nil
                default: return nil
                }
            }
            let p = GamePlaytime(story: hours("story"), storySides: hours("storySides"), completionist: hours("completionist"))
            return p.isEmpty ? nil : p
        }
        set {
            guard let p = newValue, !p.isEmpty else { raw["playtime"] = .null; return }
            var o: [String: JSONValue] = [:]
            if let v = p.story { o["story"] = .int(Int64(v)) }
            if let v = p.storySides { o["storySides"] = .int(Int64(v)) }
            if let v = p.completionist { o["completionist"] = .int(Int64(v)) }
            raw["playtime"] = .object(o)
        }
    }

    public var summary: String {
        get { string("summary") }
        set { raw["summary"] = .string(newValue) }
    }

    public var notes: String {
        get { string("notes") }
        set { raw["notes"] = .string(newValue) }
    }

    /// R2 key under `covers/` (our own copy).
    public var cover: String {
        get { string("cover") }
        set { raw["cover"] = .string(newValue) }
    }

    /// IGDB CDN URL, preferred by the web app when set.
    public var coverUrl: String {
        get { string("coverUrl") }
        set { raw["coverUrl"] = .string(newValue) }
    }

    public var favorite: Bool {
        get { bool("favorite") }
        set { raw["favorite"] = .bool(newValue) }
    }

    public var hidden: Bool {
        get { bool("hidden") }
        set { raw["hidden"] = .bool(newValue) }
    }

    /// Tag labels (not ids).
    public var tags: [String] {
        get { strings("tags") }
        set { raw["tags"] = .array(newValue.map { .string($0) }) }
    }

    /// R2 key under `saves/`; empty when there is no save.
    public var saveFile: String {
        get { string("saveFile") }
        set {
            if newValue.isEmpty { raw["saveFile"] = nil } else { raw["saveFile"] = .string(newValue) }
        }
    }

    /// Creation time, ms.
    public var added: Int64? {
        get { int64("_added") }
        set { raw["_added"] = newValue.map { .int($0) } ?? .null }
    }

    /// Last-modified time, ms: the last-writer-wins clock.
    public var ts: Int64? {
        get { int64("_ts") }
        set { raw["_ts"] = newValue.map { .int($0) } ?? .null }
    }
}

/// A HalfFrog tag ("list"): a flat label. Games refer to it by label.
public struct GameTag: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var hidden: Bool
    public var ts: Int64?

    public init(id: String, label: String, hidden: Bool, ts: Int64?) {
        self.id = id
        self.label = label
        self.hidden = hidden
        self.ts = ts
    }

    enum CodingKeys: String, CodingKey {
        case id, label, hidden
        case ts = "_ts"
        case timestamp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) { id = s } else { id = String(try c.decode(Int64.self, forKey: .id)) }
        label = (try? c.decode(String.self, forKey: .label)) ?? ""
        if let b = try? c.decode(Bool.self, forKey: .hidden) { hidden = b } else { hidden = ((try? c.decode(Int.self, forKey: .hidden)) ?? 0) != 0 }
        // `/api/tags` says `_ts`, `/api/sync/state` says `timestamp` for the same value.
        ts = (try? c.decode(Int64.self, forKey: .ts)) ?? (try? c.decode(Int64.self, forKey: .timestamp))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encode(hidden, forKey: .hidden)
        try c.encodeIfPresent(ts, forKey: .ts)
    }
}

/// A screenshot: original at `screenshots/<filename>`, thumbnail at `thumbs/<stem>.webp`.
public struct GameScreenshot: Codable, Equatable, Sendable, Identifiable {
    public var filename: String
    public var gameId: String
    public var timestamp: Int64
    /// Still waiting in the upload queue: shown from the local copy, never dropped by a pull.
    public var pendingUpload: Bool

    public var id: String { filename }

    public init(filename: String, gameId: String, timestamp: Int64, pendingUpload: Bool = false) {
        self.filename = filename
        self.gameId = gameId
        self.timestamp = timestamp
        self.pendingUpload = pendingUpload
    }

    /// The server's row id: every non-alphanumeric character of the file name becomes "_" (`index.ts:233`).
    public static func serverId(_ filename: String) -> String {
        // Per UTF-16 unit, like the JavaScript regex.
        String(filename.utf16.map { u -> Character in
            let isAlnum = (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122)
            return isAlnum ? Character(UnicodeScalar(UInt8(u))) : "_"
        })
    }

    public var serverId: String { Self.serverId(filename) }

    public static func thumbName(_ filename: String) -> String {
        let stem: Substring
        if let dot = filename.lastIndex(of: "."), dot != filename.startIndex { stem = filename[..<dot] } else { stem = Substring(filename) }
        return stem + ".webp"
    }

    public var thumbName: String { Self.thumbName(filename) }
}
