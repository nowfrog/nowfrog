import Foundation

/// A place marked as visited by hand (or scratched off in Scratch mode): a whole country, a region or a smallest unit.
/// Kept on the phone (Documents/atlas-marks.json, in the backup), apart from the photo-derived atlas.json, and merged
/// with it for everything shown (`AtlasFile.merging`).
public struct AtlasMark: Codable, Sendable, Equatable, Identifiable {
    public enum Level: String, Codable, Sendable, CaseIterable {
        case country, region, unit
    }

    /// The country's, region's or unit's id (ITA, ITA.R.19, ITA.U.083048).
    public var id: String
    public var level: Level
    public var name: String
    /// Country id.
    public var country: String
    public var region: String?
    public var province: String?
    /// "YYYY-MM-DD" it was marked (not a visit date: marks count for "every year" only).
    public var marked: String
    /// Revealed by scratching it off (rather than with the Mark button).
    public var scratched: Bool
    /// What the app knew of the country when marking (a country without photos is not in atlas.json).
    public var countryInfo: AtlasCountry?
    public var regionName: String?

    public init(id: String, level: Level, name: String, country: String, region: String? = nil, province: String? = nil,
                marked: String, scratched: Bool = false, countryInfo: AtlasCountry? = nil, regionName: String? = nil) {
        self.id = id
        self.level = level
        self.name = name
        self.country = country
        self.region = region
        self.province = province
        self.marked = marked
        self.scratched = scratched
        self.countryInfo = countryInfo
        self.regionName = regionName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        level = (try? c.decode(Level.self, forKey: .level)) ?? .unit
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        country = try c.decodeIfPresent(String.self, forKey: .country) ?? String(id.prefix(3))
        region = try c.decodeIfPresent(String.self, forKey: .region)
        province = try c.decodeIfPresent(String.self, forKey: .province)
        marked = try c.decodeIfPresent(String.self, forKey: .marked) ?? ""
        scratched = try c.decodeIfPresent(Bool.self, forKey: .scratched) ?? false
        countryInfo = try? c.decodeIfPresent(AtlasCountry.self, forKey: .countryInfo)
        regionName = try c.decodeIfPresent(String.self, forKey: .regionName)
    }

    /// "YYYY-MM-DD" of a date in the phone's calendar.
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

public struct AtlasMarks: Codable, Sendable, Equatable {
    public var version: Int
    public var marks: [AtlasMark]

    public init(marks: [AtlasMark] = []) {
        version = 1
        self.marks = marks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        marks = try c.decodeIfPresent([AtlasMark].self, forKey: .marks) ?? []
    }

    public var isEmpty: Bool { marks.isEmpty }
    public func contains(_ id: String) -> Bool { marks.contains { $0.id == id } }
    public func mark(_ id: String) -> AtlasMark? { marks.first { $0.id == id } }

    /// Adds a mark, replacing an older one of the same place.
    public mutating func add(_ m: AtlasMark) {
        marks.removeAll { $0.id == m.id }
        marks.append(m)
    }

    /// Unmarks a place (photos there keep it visited).
    public mutating func remove(_ id: String) {
        marks.removeAll { $0.id == id }
    }

    /// The marks in `url`: empty when there is none yet; nil when the file is there but cannot be read now (phone
    /// locked, data protection): the caller must not save until a later load succeeds, or the real marks would be
    /// overwritten. A file that reads but does not decode is moved aside (kept) and counts as empty.
    public static func load(from url: URL, fileManager: FileManager = .default) -> AtlasMarks? {
        switch AtlasJSONFile.read(AtlasMarks.self, from: url, fileManager: fileManager) {
        case .missing, .corrupt: return AtlasMarks()
        case .loaded(let m): return m
        case .unavailable: return nil
        }
    }

    public func save(to url: URL) throws {
        try AtlasJSONFile.save(self, to: url)
    }
}

/// Small JSON files of the Atlas section on the phone (marks, what was already revealed), written with data protection
/// (readable once the phone was unlocked after a restart, so the background backup can still copy the marks).
public enum AtlasJSONFile {
    public enum Read<T> {
        /// No file yet.
        case missing
        case loaded(T)
        /// The file is there but could not be read now (locked phone, protection, I/O): nothing may overwrite it.
        case unavailable
        /// The file read but did not decode: moved aside (kept next to it as `*.unreadable-<time>.json`).
        case corrupt
    }

    public static func read<T: Decodable>(_ type: T.Type, from url: URL, fileManager: FileManager = .default) -> Read<T> {
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unavailable }
        if let v = try? JSONDecoder().decode(T.self, from: data) { return .loaded(v) }
        let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
        guard (try? fileManager.moveItem(at: url, to: aside)) != nil else { return .unavailable }
        return .corrupt
    }

    static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    static func save<T: Encodable>(_ value: T, to url: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(value).write(to: url, options: writeOptions)
    }

    /// Moves a file written by an older build to its new place (only when the new place is still empty).
    public static func migrate(from old: URL, to new: URL, fileManager: FileManager = .default) {
        guard fileManager.fileExists(atPath: old.path), !fileManager.fileExists(atPath: new.path) else { return }
        try? fileManager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.moveItem(at: old, to: new)
    }
}

extension AtlasFile {
    /// The photo-derived places plus the ones marked by hand: a marked unit without photos is added (no photos, no
    /// days), one with photos is flagged `manual`; marked regions and countries count as visited as a whole.
    public func merging(_ marks: AtlasMarks) -> AtlasFile {
        guard !marks.isEmpty else { return self }
        var out = self
        var unitIndex = Dictionary(units.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var countryIds = Set(countries.map(\.id)), regionIds = Set(regions.map(\.id))
        func ensureCountry(_ m: AtlasMark) {
            guard !countryIds.contains(m.country) else { return }
            countryIds.insert(m.country)
            out.countries.append(m.countryInfo ?? AtlasCountry(id: m.country, name: m.level == .country ? m.name : m.country))
        }
        func ensureRegion(_ id: String?, name: String?, country: String) {
            guard let id, !regionIds.contains(id) else { return }
            regionIds.insert(id)
            out.regions.append(AtlasRegion(id: id, name: name ?? id, c: country))
        }
        for m in marks.marks {
            ensureCountry(m)
            switch m.level {
            case .country:
                out.markedCountries.insert(m.id)
            case .region:
                ensureRegion(m.id, name: m.name, country: m.country)
                out.markedRegions.insert(m.id)
            case .unit:
                ensureRegion(m.region, name: m.regionName, country: m.country)
                if let i = unitIndex[m.id] {
                    out.units[i].manual = true
                } else {
                    unitIndex[m.id] = out.units.count
                    out.units.append(AtlasUnit(id: m.id, name: m.name, c: m.country, r: m.region, p: m.province,
                                               manual: true))
                }
            }
        }
        out.countries.sort { $0.id < $1.id }
        return out
    }
}
