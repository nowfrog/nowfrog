import Foundation

/// One ExploreIT photo, as the Worker's `SELECT *` returns it (dossier §2.1), plus what only this phone knows.
public struct ExplorePhoto: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Storage key `<uuid>.<ext>`; always build URLs from it, never from `id`.
    public var filename: String
    /// Free text, conventionally `#a #b`.
    public var hashtags: String
    /// 0–5; the app only uses 5 (liked) and 0. Legacy rows hold 1–4.
    public var rating: Int
    /// Epoch ms: the server's sort key and last-modified clock (sync is last write wins on it).
    public var timestamp: Int64
    /// Epoch ms of the upload (`created_at`, patched Worker); nil on the live one.
    public var createdAt: Int64?
    /// Added on this phone and not on the server yet (the file waits in the upload queue).
    public var pendingUpload: Bool

    public init(id: String, filename: String, hashtags: String, rating: Int, timestamp: Int64, createdAt: Int64?,
                pendingUpload: Bool = false) {
        self.id = id
        self.filename = filename
        self.hashtags = hashtags
        self.rating = rating
        self.timestamp = timestamp
        self.createdAt = createdAt
        self.pendingUpload = pendingUpload
    }

    public var liked: Bool { rating == 5 }
    public var tags: [String] { ExploreTags.parse(hashtags) }
    /// The date the grids sort by: the upload date when the server keeps it, else `timestamp` (bug B3).
    public var sortDate: Int64 { createdAt ?? timestamp }
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(sortDate) / 1000) }

    enum CodingKeys: String, CodingKey {
        case id, filename, hashtags, rating, timestamp
        case createdAt = "created_at"
        case pendingUpload
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        filename = try c.decode(String.self, forKey: .filename)
        guard ExploreFilename.isSafe(filename) else {
            throw DecodingError.dataCorruptedError(forKey: .filename, in: c, debugDescription: "unsafe filename")
        }
        hashtags = (try? c.decodeIfPresent(String.self, forKey: .hashtags)) ?? ""
        rating = Self.int(c, .rating) ?? 0
        timestamp = Self.int64(c, .timestamp) ?? 0
        createdAt = Self.int64(c, .createdAt)
        pendingUpload = (try? c.decodeIfPresent(Bool.self, forKey: .pendingUpload)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(filename, forKey: .filename)
        try c.encode(hashtags, forKey: .hashtags)
        try c.encode(rating, forKey: .rating)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        if pendingUpload { try c.encode(true, forKey: .pendingUpload) }
    }

    /// The local server echoes `rating` as the raw form string; JSON numbers may come as doubles.
    static func int(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        int64(c, key).map { Int(clamping: $0) }
    }

    static func int64(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key), d.isFinite { return Int64(d) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(s) ?? Double(s).map { Int64($0) } }
        return nil
    }
}

extension ExplorePhoto {
    /// A server list, skipping rows that cannot be used (an unsafe filename, a missing field) instead of failing.
    public static func decodeList(_ data: Data) throws -> [ExplorePhoto] {
        struct Lossy: Decodable {
            let photo: ExplorePhoto?
            init(from decoder: Decoder) throws { photo = try? ExplorePhoto(from: decoder) }
        }
        return try JSONDecoder().decode([Lossy].self, from: data).compactMap(\.photo)
    }
}

/// Server filenames become file names on this phone: only plain `<name>.<ext>` is accepted, so nothing can reach
/// outside its folder (`..`, `/`, `\`, hidden files). Pattern: `^[A-Za-z0-9_-][A-Za-z0-9._ ()-]{0,200}$`, no `..`.
public enum ExploreFilename {
    public static func isSafe(_ name: String) -> Bool {
        guard (1...201).contains(name.utf8.count), !name.contains("..") else { return false }
        for (i, b) in name.utf8.enumerated() {
            let letterOrDigit = (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
            // After the first character also `.`, space and parentheses: 13 live photos are named `x (1).jpg`.
            let allowed = letterOrDigit || b == 0x5F || b == 0x2D || (i > 0 && (b == 0x2E || b == 0x20 || b == 0x28 || b == 0x29))
            if !allowed { return false }
        }
        return true
    }

    /// `folder/name`, or nil when the name is unsafe or the result would not sit directly inside the folder.
    public static func path(in folder: URL, _ name: String) -> URL? {
        guard isSafe(name) else { return nil }
        let target = folder.appendingPathComponent(name, isDirectory: false)
        var base = folder.standardizedFileURL.path
        if !base.hasSuffix("/") { base += "/" }
        guard target.standardizedFileURL.path.hasPrefix(base) else { return nil }
        return target
    }
}

/// A tag with its photo count and up to three previews (`GET /api/photos/tags`, computed on the phone).
public struct ExploreTagSummary: Equatable, Sendable, Identifiable {
    public let name: String
    public let count: Int
    public let previews: [ExplorePhoto]
    public var id: String { name }
}

public enum ExploreTags {
    static func pieces(_ s: String) -> [Substring] {
        s.split(whereSeparator: { $0.isWhitespace || $0 == "," })
    }

    /// Split on whitespace/commas, strip one leading `#`, lower-case, drop empties (server rule), without repeats.
    public static func parse(_ hashtags: String?) -> [String] {
        guard let hashtags else { return [] }
        var seen = Set<String>()
        var out: [String] = []
        for piece in pieces(hashtags) {
            var t = Substring(piece)
            if t.hasPrefix("#") { t = t.dropFirst() }
            let tag = t.trimmingCharacters(in: .whitespaces).lowercased()
            if !tag.isEmpty, seen.insert(tag).inserted { out.append(tag) }
        }
        return out
    }

    /// What the editor saves: `#a #b`, lower-case, single spaces (the web's normalisation, plus lower case).
    public static func normalize(_ input: String) -> String {
        parse(input).map { "#\($0)" }.joined(separator: " ")
    }

    /// Every tag, A–Z, with its count and the three newest photos as previews.
    public static func summaries(_ photos: [ExplorePhoto]) -> [ExploreTagSummary] {
        var byTag: [String: [ExplorePhoto]] = [:]
        for p in photos {
            for t in p.tags { byTag[t, default: []].append(p) }
        }
        return byTag.map { name, list in
            let newest = list.sorted { $0.sortDate != $1.sortDate ? $0.sortDate > $1.sortDate : $0.id < $1.id }
            return ExploreTagSummary(name: name, count: list.count, previews: Array(newest.prefix(3)))
        }
        .sorted { $0.name < $1.name }
    }
}

/// Explore's sort orders (Settings › Explore Sort Order).
public enum ExploreSort: String, CaseIterable, Codable, Sendable {
    case random, newest, oldest

    public var label: String {
        switch self {
        case .random: return "Random"
        case .newest: return "Newest first"
        case .oldest: return "Oldest first"
        }
    }
}

public enum ExploreOrder {
    /// The PWA's session shuffle score (`utils/shuffle.ts`): FNV-1a style over the id's UTF-16 units.
    public static func score(_ id: String, seed: UInt32) -> UInt32 {
        var h = seed
        for unit in id.utf16 {
            h ^= UInt32(unit)
            h = h &* 16_777_619
        }
        return h
    }

    /// A new seed per launch, like the web's sessionStorage seed.
    public static func newSeed() -> UInt32 { UInt32.random(in: 0..<2_147_483_647) }

    /// The whole library in the chosen order (the web only sorted the first page: bug B2).
    public static func sorted(_ photos: [ExplorePhoto], by sort: ExploreSort, seed: UInt32) -> [ExplorePhoto] {
        switch sort {
        case .random:
            return photos.map { ($0, score($0.id, seed: seed)) }
                .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.id < $1.0.id }
                .map(\.0)
        case .newest:
            return photos.sorted { $0.sortDate != $1.sortDate ? $0.sortDate > $1.sortDate : $0.id < $1.id }
        case .oldest:
            return photos.sorted { $0.sortDate != $1.sortDate ? $0.sortDate < $1.sortDate : $0.id < $1.id }
        }
    }

    /// Photos carrying the tag (`#` and case ignored), in the given order.
    public static func tagged(_ photos: [ExplorePhoto], _ tag: String) -> [ExplorePhoto] {
        guard let wanted = ExploreTags.parse(tag).first else { return [] }
        return photos.filter { $0.tags.contains(wanted) }
    }
}

/// The Profile page: liked photos in a saved order, rows of three with optional captions (dossier §1.7).
public enum ExploreProfile {
    public static let rowSize = 3

    /// Liked photos (rating 5) in the saved order; liked photos missing from it follow in the given order.
    public static func liked(_ photos: [ExplorePhoto], order: [String]) -> [ExplorePhoto] {
        let liked = photos.filter(\.liked)
        let byId = Dictionary(liked.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        var out: [ExplorePhoto] = []
        for id in order {
            if let p = byId[id], seen.insert(id).inserted { out.append(p) }
        }
        for p in liked where seen.insert(p.id).inserted { out.append(p) }
        return out
    }

    public static func decodeOrder(_ value: String?) -> [String] {
        guard let value, let data = value.data(using: .utf8),
              let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return ids
    }

    public static func encodeOrder(_ ids: [String]) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return (try? e.encode(ids)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// `{"0":"caption",...}`: row index → text. Keys that are not numbers are skipped.
    public static func decodeTexts(_ value: String?) -> [Int: String] {
        guard let value, let data = value.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        var out: [Int: String] = [:]
        for (k, v) in raw { if let i = Int(k), i >= 0 { out[i] = v } }
        return out
    }

    /// Non-empty captions only, keys in numeric order.
    public static func encodeTexts(_ texts: [Int: String]) -> String {
        let kept = texts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted { $0.key < $1.key }
        var parts: [String] = []
        for (k, v) in kept {
            let e = JSONEncoder()
            e.outputFormatting = [.withoutEscapingSlashes]
            let quoted = (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
            parts.append("\"\(k)\":\(quoted)")
        }
        return "{" + parts.joined(separator: ",") + "}"
    }

    /// Tap-to-move: the web's `splice(from, 1)` then `splice(to, 0, moved)`.
    public static func move<T>(_ items: [T], from: Int, to: Int) -> [T] {
        guard items.indices.contains(from), from != to else { return items }
        var out = items
        let moved = out.remove(at: from)
        out.insert(moved, at: min(max(0, to), out.count))
        return out
    }

    /// Keeps captions with their photos when the liked list changes (bug B14): each caption follows the first photo
    /// of its row that is still liked; a row with none left keeps its index (at most the last row). Captions that
    /// land on the same row are joined.
    public static func rekey(_ texts: [Int: String], old: [String], new: [String]) -> [Int: String] {
        guard !texts.isEmpty, !new.isEmpty, old != new else { return texts }
        var position: [String: Int] = [:]
        for (i, id) in new.enumerated() where position[id] == nil { position[id] = i }
        let lastRow = (new.count - 1) / rowSize
        var out: [Int: String] = [:]
        for (row, text) in texts.sorted(by: { $0.key < $1.key }) {
            let start = row * rowSize
            let members = start < old.count ? Array(old[start..<min(start + rowSize, old.count)]) : []
            let target = members.lazy.compactMap { position[$0] }.first.map { $0 / rowSize } ?? min(row, lastRow)
            if let existing = out[target] { out[target] = existing + "\n" + text } else { out[target] = text }
        }
        return out
    }
}
