import Foundation

/// A tab of the bottom bar: a group screen, a single section opened at its root, or one of the two fixed tabs
/// (More and Search, always present, never in the chosen list).
public enum ShellTab: Hashable, Sendable {
    case today, library, diary, social, life
    case section(AppSection)
    case more
    case search

    /// The group screens, in their default order.
    public static let groups: [ShellTab] = [.today, .library, .diary, .social, .life]

    private static let sectionPrefix = "section:"

    /// Stable id used in `preferences.json`: `today`, `section:reminders`, `search`.
    public var id: String {
        switch self {
        case .today: return "today"
        case .library: return "library"
        case .diary: return "diary"
        case .social: return "social"
        case .life: return "life"
        case .more: return "more"
        case .search: return "search"
        case .section(let s): return Self.sectionPrefix + s.rawValue
        }
    }

    public init?(id: String) {
        if id.hasPrefix(Self.sectionPrefix) {
            guard let s = AppSection(rawValue: String(id.dropFirst(Self.sectionPrefix.count))) else { return nil }
            self = .section(s)
            return
        }
        switch id {
        case "today": self = .today
        case "library": self = .library
        case "diary": self = .diary
        case "social": self = .social
        case "life": self = .life
        case "more": self = .more
        case "search": self = .search
        default: return nil
        }
    }

    public var isGroup: Bool { Self.groups.contains(self) }

    /// More and Search: always in the bar, after the chosen tabs.
    public var isFixed: Bool { self == .more || self == .search }
}

/// The owner's shell choices: which tabs sit in the bottom bar (at most 3, then More and Search), which one opens at launch,
/// and the accent colour. Always valid: every initializer and setter normalises.
public struct ShellPreferences: Equatable, Sendable {
    /// Three chosen tabs + our More + Search = five, so iOS never adds its own "More" (whose navigation bar doubled
    /// the back button over a tab's stack).
    public static let maxTabs = 3
    public static let defaultTabs: [ShellTab] = [.today, .library, .life]
    public static let `default` = ShellPreferences()

    public private(set) var tabs: [ShellTab]
    public private(set) var launchTab: ShellTab
    /// `#RRGGBB`, or nil for the app's default accent.
    public private(set) var accentHex: String?

    public init(tabs: [ShellTab] = ShellPreferences.defaultTabs, launchTab: ShellTab = .today, accentHex: String? = nil) {
        self.tabs = Self.normalize(tabs)
        self.launchTab = .today
        self.accentHex = AccentPalette.normalize(accentHex)
        setLaunchTab(launchTab)
    }

    public var canAddTab: Bool { tabs.count < Self.maxTabs }

    /// Groups that are not in the bar: More lists them so nothing becomes unreachable.
    public var hiddenGroups: [ShellTab] { ShellTab.groups.filter { !tabs.contains($0) } }

    public mutating func setTabs(_ newTabs: [ShellTab]) {
        tabs = Self.normalize(newTabs)
        setLaunchTab(launchTab)
    }

    /// The launch tab must be visible: one of the tabs, More or Search; anything else falls back to the first tab.
    public mutating func setLaunchTab(_ tab: ShellTab) {
        launchTab = (tab.isFixed || tabs.contains(tab)) ? tab : tabs[0]
    }

    public mutating func setAccent(_ hex: String?) {
        accentHex = AccentPalette.normalize(hex)
    }

    private static func normalize(_ list: [ShellTab]) -> [ShellTab] {
        var seen = Set<ShellTab>()
        let unique = list.filter { !$0.isFixed && seen.insert($0).inserted }
        let capped = Array(unique.prefix(maxTabs))
        return capped.isEmpty ? defaultTabs : capped
    }
}

extension ShellPreferences: Codable {
    private enum CodingKeys: String, CodingKey { case version, tabs, launchTab, accent }

    /// Tolerant: unknown tab ids are dropped, missing keys take the defaults, a bad colour means the default accent.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ids = (try? c.decodeIfPresent([String].self, forKey: .tabs)) ?? nil
        let launch = (try? c.decodeIfPresent(String.self, forKey: .launchTab)) ?? nil
        let accent = (try? c.decodeIfPresent(String.self, forKey: .accent)) ?? nil
        self.init(tabs: ids.map { $0.compactMap(ShellTab.init(id:)) } ?? Self.defaultTabs,
                  launchTab: launch.flatMap(ShellTab.init(id:)) ?? .today,
                  accentHex: accent)
        // A launch tab this version does not know is not visible: the first tab opens.
        if launch != nil, launch.flatMap(ShellTab.init(id:)) == nil { setLaunchTab(tabs[0]) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(tabs.map(\.id), forKey: .tabs)
        try c.encode(launchTab.id, forKey: .launchTab)
        try c.encodeIfPresent(accentHex, forKey: .accent)
    }
}

/// Reads and writes `Documents/Profile/preferences.json` (in Files and in the off-phone backup).
public struct ShellPreferencesStore: Sendable {
    public static let fileName = "preferences"
    /// Path relative to Documents, as used by the backup.
    public static let relativePath = UserFolder.profile.rawValue + "/" + fileName + ".json"

    private let store: JSONFileStore

    public init(folders: LocalFolders) {
        store = JSONFileStore(directory: folders.url(.profile))
    }

    public var fileURL: URL { store.fileURL(Self.fileName) }

    /// Defaults when there is no file yet. A corrupt file is moved aside by `JSONFileStore` and reported as an error.
    public func load() throws -> ShellPreferences {
        try store.read(ShellPreferences.self, name: Self.fileName) ?? .default
    }

    public func save(_ preferences: ShellPreferences) throws {
        try store.write(preferences, name: Self.fileName)
    }
}

/// Section names in Search: the query (trimmed, case- and accent-insensitive) must start a word of a field.
public enum SectionNameMatch {
    public static func matches(_ query: String, _ fields: [String]) -> Bool {
        let q = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return false }
        return fields.contains { field in
            let f = fold(field)
            if f.hasPrefix(q) { return true }
            return f.split(whereSeparator: { $0.isWhitespace || $0 == "·" }).contains { $0.hasPrefix(q) }
        }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

public struct AccentPreset: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// `#RRGGBB`
    public let hex: String
}

/// The accent colours offered in Settings › Appearance, plus the hex helpers for a custom colour.
public enum AccentPalette {
    /// The first is the app's own green (the AccentColor asset), used when no colour is chosen.
    public static let presets: [AccentPreset] = [
        AccentPreset(id: "frog", name: "Frog Green", hex: "#248A3D"),
        AccentPreset(id: "blue", name: "Blue", hex: "#007AFF"),
        AccentPreset(id: "indigo", name: "Indigo", hex: "#5856D6"),
        AccentPreset(id: "purple", name: "Purple", hex: "#AF52DE"),
        AccentPreset(id: "pink", name: "Pink", hex: "#FF2D55"),
        AccentPreset(id: "red", name: "Red", hex: "#FF3B30"),
        AccentPreset(id: "orange", name: "Orange", hex: "#FF9500"),
        AccentPreset(id: "gold", name: "Gold", hex: "#C99A06"),
        AccentPreset(id: "mint", name: "Mint", hex: "#00A89D"),
        AccentPreset(id: "teal", name: "Teal", hex: "#30B0C7"),
        AccentPreset(id: "graphite", name: "Graphite", hex: "#6E6E73"),
    ]

    public static var defaultPreset: AccentPreset { presets[0] }

    /// The preset a stored colour stands for; nil (no choice) is the default preset, a custom colour has none.
    public static func preset(for hex: String?) -> AccentPreset? {
        guard let hex else { return defaultPreset }
        let n = normalize(hex)
        return presets.first { $0.hex == n }
    }

    /// `#RRGGBB` uppercase, or nil when the text is not a 6-digit hex colour (a leading `#` is optional).
    public static func normalize(_ text: String?) -> String? {
        guard let value = rgb(text) else { return nil }
        return hex(value)
    }

    public static func rgb(_ text: String?) -> UInt32? {
        guard var s = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, s.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(s, radix: 16)
    }

    public static func hex(_ rgb: UInt32) -> String {
        "#" + String(format: "%06X", rgb & 0xFFFFFF)
    }

    /// Components in 0...1 (clamped), as a colour picker returns them.
    public static func hex(red: Double, green: Double, blue: Double) -> String {
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return hex(byte(red) << 16 | byte(green) << 8 | byte(blue))
    }
}
