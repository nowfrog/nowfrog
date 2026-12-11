import Foundation

/// The Saved list's filters: text, read state, favourites, type, tag. Newest first.
public struct SavedQuery: Equatable, Sendable {
    public enum Show: String, CaseIterable, Sendable {
        case all, unread, favorites

        public var title: String {
            switch self {
            case .all: return "All"
            case .unread: return "Unread"
            case .favorites: return "Favourites"
            }
        }
    }

    public var text: String
    public var show: Show
    public var group: SavedGroup?
    public var tag: String?

    public init(text: String = "", show: Show = .all, group: SavedGroup? = nil, tag: String? = nil) {
        self.text = text
        self.show = show
        self.group = group
        self.tag = tag
    }

    /// `text` gives an item's full text (articles, captions) when it is loaded.
    public func apply(_ items: [SavedItem], text fullText: (String) -> String? = { _ in nil }) -> [SavedItem] {
        let terms = SearchIndex.words(SearchIndex.fold(text)).map(String.init)
        return items.filter { item in
            switch show {
            case .all: break
            case .unread: if item.isRead { return false }
            case .favorites: if !item.isFavorite { return false }
            }
            if let group, item.kind.group != group { return false }
            if let tag, !item.tags.contains(tag) { return false }
            guard !terms.isEmpty else { return true }
            let fields = [item.title, item.author ?? "", item.site ?? "", item.excerpt ?? "", item.url ?? "",
                          item.tags.joined(separator: " ")].joined(separator: "\n")
            let haystack = SearchIndex.fold(fields)
            if terms.allSatisfy({ haystack.contains($0) }) { return true }
            guard let body = fullText(item.id) else { return false }
            let all = haystack + "\n" + SearchIndex.fold(body)
            return terms.allSatisfy { all.contains($0) }
        }
        .sorted { $0.savedAt != $1.savedAt ? $0.savedAt > $1.savedAt : $0.id > $1.id }
    }

    /// Every tag in use, sorted.
    public static func tags(in items: [SavedItem]) -> [String] {
        Array(Set(items.flatMap(\.tags))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// "travel, Italy , travel" → ["travel", "Italy"].
    public static func parseTags(_ raw: String) -> [String] {
        var out: [String] = []
        for piece in raw.split(whereSeparator: { $0 == "," || $0 == "#" || $0.isNewline }) {
            let t = piece.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty && !out.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) { out.append(String(t.prefix(40))) }
        }
        return out
    }
}

/// Saved items in the global search (and Spotlight): a hit opens the item.
public enum SavedSearch {
    public static let maxBodyCharacters = 20_000

    public static func items(_ items: [SavedItem], text: (String) -> String?) -> [SearchItem] {
        items.map { item in
            let subtitle = [item.author, item.site].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
            var body = [item.excerpt ?? "", item.tags.joined(separator: " "), item.url ?? ""].joined(separator: "\n")
            if let t = text(item.id) { body += "\n" + String(t.prefix(maxBodyCharacters)) }
            return SearchItem(id: "saved:\(item.id)", section: .saved, title: item.title,
                              subtitle: subtitle.isEmpty ? item.kind.title : subtitle, body: body, date: item.savedAt)
        }
    }
}
