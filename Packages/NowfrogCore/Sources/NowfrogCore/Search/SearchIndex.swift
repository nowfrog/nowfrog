import Foundation

/// Every section of the app, in the order search results are grouped when scores tie.
public enum AppSection: String, CaseIterable, Codable, Sendable {
    case music, movies, tvShows, books, games, shop, wardrobe, journal, exploreit, smileai
    case social, presence, rss, reminders, calendar, finance, subscriptions, voiceMemos, counters, notes
    /// Pocket-like archive of links and media (Library).
    case saved
    /// The photo archive (Library). Private: never indexed, never on Today, Siri or Spotlight.
    case photos
    /// Places visited, from the photos' positions (Library). Private like Photos.
    case atlas
    /// Life › Inventory: physical objects and their value. Private like Finance: never indexed, on Today, Siri or Spotlight.
    case inventory
}

public struct SearchItem: Codable, Equatable, Sendable, Identifiable {
    /// "<section>:<native id>"
    public let id: String
    public let section: AppSection
    public let title: String
    public let subtitle: String
    /// Longer text searched too, e.g. a transcript or an entry's text.
    public let body: String
    public let date: Date?

    public init(id: String, section: AppSection, title: String, subtitle: String = "", body: String = "", date: Date? = nil) {
        self.id = id
        self.section = section
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.date = date
    }
}

public struct SearchResultGroup: Equatable, Sendable {
    public let section: AppSection
    public let items: [SearchItem]
}

/// The global search: one query across every section, case- and accent-insensitive, works offline.
public actor SearchIndex {
    private struct Entry {
        let item: SearchItem
        let title: String
        let titleWords: [Substring]
        let subtitle: String
        let body: String
    }

    private var entries: [String: Entry] = [:]
    /// Entries prepared (folded) so far; the tests check unchanged items are not prepared again.
    private(set) var prepared = 0

    public init() {}

    /// Sections whose content never enters the index, whoever sends it: the Journal is searched only inside
    /// the unlocked section, on the entries it holds in memory.
    public static let neverIndexed: Set<AppSection> = [.journal, .photos, .atlas, .inventory]

    /// Replaces a section's items. Items identical to the ones already indexed keep their prepared entry: sections
    /// re-send everything after each change (TV Shows: tens of thousands of episodes), and folding all of them
    /// again each time kept a core busy for seconds.
    public func replace(section: AppSection, items: [SearchItem]) {
        var next = entries.filter { $0.value.item.section != section }
        for item in items where !Self.neverIndexed.contains(item.section) {
            if let old = entries[item.id], old.item == item {
                next[item.id] = old
            } else {
                next[item.id] = Self.entry(item)
                prepared += 1
            }
        }
        entries = next
    }

    private static func entry(_ item: SearchItem) -> Entry {
        let title = fold(item.title)
        return Entry(item: item, title: title, titleWords: words(title), subtitle: fold(item.subtitle), body: fold(item.body))
    }

    public func upsert(_ item: SearchItem) {
        guard !Self.neverIndexed.contains(item.section) else { return }
        entries[item.id] = Self.entry(item)
        prepared += 1
    }

    public func remove(id: String) { entries[id] = nil }

    public func search(_ query: String, sections: Set<AppSection>? = nil, limitPerSection: Int = 5) -> [SearchResultGroup] {
        let terms = Self.words(Self.fold(query)).map(String.init)
        guard !terms.isEmpty else { return [] }

        var scored: [(entry: Entry, score: Int)] = []
        for entry in entries.values {
            if let sections, !sections.contains(entry.item.section) { continue }
            var total = 0
            var matchedAll = true
            for term in terms {
                guard let s = Self.score(term, entry) else { matchedAll = false; break }
                total += s
            }
            if matchedAll { scored.append((entry, total)) }
        }

        let bySection = Dictionary(grouping: scored, by: { $0.entry.item.section })
        let order = AppSection.allCases
        let groups: [(section: AppSection, best: Int, items: [SearchItem])] = bySection.map { section, hits in
            let sorted = hits.sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return ($0.entry.item.date ?? .distantPast) > ($1.entry.item.date ?? .distantPast)
            }
            return (section, sorted.first?.score ?? 0, sorted.prefix(limitPerSection).map { $0.entry.item })
        }
        return groups.sorted {
            if $0.best != $1.best { return $0.best > $1.best }
            return order.firstIndex(of: $0.section)! < order.firstIndex(of: $1.section)!
        }.map { SearchResultGroup(section: $0.section, items: $0.items) }
    }

    /// 3 = a title word starts with the term, 2 = title contains it, 1 = subtitle, 0 = body, nil = no match.
    private static func score(_ term: String, _ e: Entry) -> Int? {
        if e.titleWords.contains(where: { $0.hasPrefix(term) }) { return 3 }
        if e.title.contains(term) { return 2 }
        if e.subtitle.contains(term) { return 1 }
        if e.body.contains(term) { return 0 }
        return nil
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    static func words(_ s: String) -> [Substring] {
        s.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
    }
}
