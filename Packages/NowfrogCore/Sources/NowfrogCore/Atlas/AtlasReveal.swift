import Foundation

/// What the Atlas already revealed (scratched off) on this phone: Application Support/nowfrog/atlas-seen.json. Each
/// country and unit is revealed once; a place visited since the last look is offered for scratching the next time
/// Atlas opens.
public struct AtlasSeen: Codable, Sendable, Equatable {
    /// Bumped to reveal everything once more: a file of an older version counts as never opened (2: Atlas v2, Andrea
    /// wants to scratch every place from the start once).
    public static let currentVersion = 3  // 3: reset again for the v3 coating and coin (1.4.0)

    public var version: Int
    public var countries: Set<String>
    public var units: Set<String>

    public init(countries: Set<String> = [], units: Set<String> = [], version: Int = AtlasSeen.currentVersion) {
        self.version = version
        self.countries = countries
        self.units = units
    }

    /// The places already revealed, as the reveal must use them: nil (everything new) for a file written before the
    /// current version. The old file stays until the first place is revealed and saved (then with the new version), so
    /// quitting before that resets again: every place is new exactly once.
    public static func current(_ s: AtlasSeen?) -> AtlasSeen? {
        guard let s, s.version >= currentVersion else { return nil }
        return s
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        countries = try c.decodeIfPresent(Set<String>.self, forKey: .countries) ?? []
        units = try c.decodeIfPresent(Set<String>.self, forKey: .units) ?? []
    }

    /// Everything visible now (every year): what to store once a reveal played or was skipped.
    public static func of(_ stats: AtlasStats) -> AtlasSeen {
        AtlasSeen(countries: Set(stats.countries.map(\.id)), units: stats.visitedUnits)
    }

    /// Seen now plus `other` (a place unmarked later and visited again is revealed again only if it left both).
    public func union(_ other: AtlasSeen) -> AtlasSeen {
        AtlasSeen(countries: countries.union(other.countries), units: units.union(other.units),
                  version: max(version, other.version, AtlasSeen.currentVersion))
    }

    /// `.missing` when Atlas was never opened on this phone (everything is new); `.unavailable` when the file is there
    /// but cannot be read now: no reveal and no save until it can.
    public static func load(from url: URL, fileManager: FileManager = .default) -> AtlasJSONFile.Read<AtlasSeen> {
        AtlasJSONFile.read(AtlasSeen.self, from: url, fileManager: fileManager)
    }

    public func save(to url: URL) throws {
        try AtlasJSONFile.save(self, to: url)
    }
}

/// The scratch-off when Atlas opens: the places visited since the last look, in the order they were first visited,
/// one at a time; the globe turns to each, a coating card lies over its outline and Andrea scratches it off with a coin
/// (or taps Reveal). Each step is saved as seen once scratched. At most `maxSteps` are queued (the most recent ones);
/// the rest are cleared with the last.
public struct AtlasRevealPlan: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        /// A country visited for the first time: its whole outline is scratched off (its new units with it).
        case country(id: String, units: [String])
        /// A new unit in a country already revealed.
        case unit(id: String, country: String)

        public var country: String {
            switch self {
            case let .country(id, _): return id
            case let .unit(_, c): return c
            }
        }

        /// The place scratched in this step (a country or a unit).
        public var id: String {
            switch self {
            case let .country(id, _): return id
            case let .unit(id, _): return id
            }
        }

        public var isCountry: Bool {
            if case .country = self { return true }
            return false
        }

        /// What this step reveals, to remember once it is scratched.
        public var revealed: AtlasSeen {
            switch self {
            case let .country(id, units): return AtlasSeen(countries: [id], units: Set(units))
            case let .unit(id, _): return AtlasSeen(units: [id])
            }
        }
    }

    public var steps: [Step]
    /// New units revealed without their own animation (beyond the cap).
    public var silent: [String]
    public var newCountries: [String]
    public var newUnits: [String]
    /// "+3 comuni, +1 country".
    public var summary: String

    public var isEmpty: Bool { newCountries.isEmpty && newUnits.isEmpty }

    /// Scratched one at a time by hand: enough for a reset of every country, with "Reveal All" to finish at once.
    public static let maxSteps = 40

    /// `stats` must be every year's (year nil) of the merged file; `seen` nil on the first open.
    public static func make(file: AtlasFile, stats: AtlasStats, seen: AtlasSeen?, maxSteps: Int = AtlasRevealPlan.maxSteps)
        -> AtlasRevealPlan {
        let seen = seen ?? AtlasSeen()
        let unitsById = Dictionary(file.units.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newCountryIds = stats.countries.map(\.id).filter { !seen.countries.contains($0) }
        let newCountrySet = Set(newCountryIds)
        let newUnits = stats.visitedUnits.filter { !seen.units.contains($0) }.sorted()
        func first(_ unit: String) -> String { unitsById[unit]?.firstDay ?? "9999" }
        let firstOfCountry = Dictionary(stats.countries.map { ($0.id, $0.firstDay ?? "9999") }, uniquingKeysWith: { a, _ in a })

        var all: [(day: String, step: Step)] = []
        for c in newCountryIds {
            let us = newUnits.filter { unitsById[$0]?.c == c }.sorted { (first($0), $0) < (first($1), $1) }
            all.append((firstOfCountry[c] ?? "9999", .country(id: c, units: us)))
        }
        for u in newUnits {
            guard let unit = unitsById[u], !newCountrySet.contains(unit.c) else { continue }
            all.append((first(u), .unit(id: u, country: unit.c)))
        }
        all.sort { ($0.day, $0.step.country, stepId($0.step)) < ($1.day, $1.step.country, stepId($1.step)) }
        let kept = Array(all.suffix(max(0, maxSteps)))
        let dropped = all.dropLast(kept.count)
        var silent: [String] = []
        for d in dropped {
            switch d.step {
            case let .unit(id, _): silent.append(id)
            case let .country(_, us): silent += us
            }
        }
        let summary = Self.summary(newUnits: newUnits, newCountries: newCountryIds.count, file: file)
        return AtlasRevealPlan(steps: kept.map(\.step), silent: silent, newCountries: newCountryIds, newUnits: newUnits,
                               summary: summary)
    }

    private static func stepId(_ s: Step) -> String { s.id }

    /// The file as shown after `done` steps were scratched: the places of the later steps (and the silent ones until
    /// every step is done) still under the coating. `done` 0 is the file as it was at the last look.
    public func file(_ file: AtlasFile, afterSteps done: Int) -> AtlasFile {
        let later = steps.dropFirst(max(0, done))
        var hiddenCountries = Set<String>(), hiddenUnits = Set<String>()
        for s in later {
            switch s {
            case let .country(id, units):
                hiddenCountries.insert(id)
                hiddenUnits.formUnion(units)
            case let .unit(id, _):
                hiddenUnits.insert(id)
            }
        }
        if done < steps.count {
            hiddenUnits.formUnion(silent)
            // a country whose step was capped away is revealed with the silent units
            hiddenCountries.formUnion(Set(newCountries).subtracting(steps.filter(\.isCountry).map(\.id)))
        }
        guard !hiddenUnits.isEmpty || !hiddenCountries.isEmpty else { return file }
        var f = file
        f.units.removeAll { hiddenUnits.contains($0.id) || hiddenCountries.contains($0.c) }
        f.markedCountries.subtract(hiddenCountries)
        f.markedRegions = f.markedRegions.filter { !hiddenCountries.contains(String($0.prefix(3))) }
        return f
    }

    /// What is revealed once `done` steps were scratched, on top of `base` (the places seen before).
    public func seen(afterSteps done: Int, base: AtlasSeen?) -> AtlasSeen {
        var s = base ?? AtlasSeen()
        for step in steps.prefix(max(0, done)) { s = s.union(step.revealed) }
        if done >= steps.count {
            s = s.union(AtlasSeen(countries: Set(newCountries), units: Set(newUnits)))
        }
        return s
    }

    /// "+3 comuni, +2 communes, +1 country": units by their country's label (most first), then countries.
    static func summary(newUnits: [String], newCountries: Int, file: AtlasFile) -> String {
        let countryOf = Dictionary(file.units.map { ($0.id, $0.c) }, uniquingKeysWith: { a, _ in a })
        let labels = Dictionary(file.countries.map { ($0.id, $0.unitLabel) }, uniquingKeysWith: { a, _ in a })
        var byLabel: [String: Int] = [:]
        for u in newUnits { byLabel[labels[countryOf[u] ?? ""] ?? "places", default: 0] += 1 }
        var parts = byLabel.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .map { "+\(AtlasStats.number($0.value)) \($0.value == 1 ? AtlasLabels.singular($0.key) : $0.key)" }
        if newCountries > 0 { parts.append("+\(newCountries) \(newCountries == 1 ? "country" : "countries")") }
        return parts.joined(separator: ", ")
    }
}

/// Unit labels are plural in the data ("comuni", "counties"); the singular for "+1 comune".
public enum AtlasLabels {
    public static func singular(_ plural: String) -> String {
        let special = ["comuni": "comune", "people": "person", "places": "place", "units": "unit"]
        if let s = special[plural] { return s }
        if plural.hasSuffix("ies") { return String(plural.dropLast(3)) + "y" }
        for suffix in ["ches", "shes", "sses", "xes"] where plural.hasSuffix(suffix) { return String(plural.dropLast(2)) }
        if plural.hasSuffix("s") { return String(plural.dropLast()) }
        return plural
    }
}
