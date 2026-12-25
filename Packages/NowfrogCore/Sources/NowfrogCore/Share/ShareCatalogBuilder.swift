import Foundation

/// The share sheet's lists from the sections' own records. Only what a pick needs (id, title, a second line):
/// locked and deleted notes, archived clothes and trashed or merged Shop items are left out. The Journal has none.
public enum ShareCatalogBuilder {
    public static func games(_ games: [GameRecord]) -> [ShareCatalog.Entry] {
        games.map { g in
            ShareCatalog.Entry(id: g.id, title: g.title.isEmpty ? "Untitled" : g.title, detail: g.platform, hasFile: !g.saveFile.isEmpty)
        }
        .sorted(by: byTitle)
    }

    /// Most recently changed first (as the Notes list), never a locked or deleted note.
    public static func notes(_ notes: [Note]) -> [ShareCatalog.Entry] {
        notes.filter { !$0.locked && $0.deletedAt == nil }
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .map { ShareCatalog.Entry(id: $0.id.uuidString, title: $0.title.isEmpty ? "New Note" : $0.title, detail: $0.folder) }
    }

    public static func wardrobe(_ items: [WardrobeItem]) -> [ShareCatalog.Entry] {
        items.filter { !$0.archived }
            .map { ShareCatalog.Entry(id: $0.id.uuidString, title: $0.displayTitle, detail: $0.displaySubtitle ?? $0.category.title) }
            .sorted(by: byTitle)
    }

    public static func shop(_ items: [ShopItem]) -> [ShareCatalog.Entry] {
        items.filter { $0.mergedAt == nil && $0.trashedAt == nil }
            .sorted { $0.id > $1.id }
            .map { ShareCatalog.Entry(id: String($0.id), title: $0.title.isEmpty ? "Item \($0.id)" : $0.title) }
    }

    public static func books(_ books: [Book]) -> [ShareCatalog.Entry] {
        books.filter { !$0.id.isEmpty }
            .map { ShareCatalog.Entry(id: $0.id, title: $0.title.isEmpty ? "Untitled" : $0.title, detail: $0.authors.joined(separator: ", ")) }
            .sorted(by: byTitle)
    }

    /// Each film once, whatever lists it is in.
    public static func movies(_ catalog: MovieCatalog) -> [ShareCatalog.Entry] {
        var seen: Set<Int> = []
        var out: [ShareCatalog.Entry] = []
        for list in catalog.lists {
            for m in catalog.movies[list.slug] ?? [] where seen.insert(m.id).inserted {
                out.append(ShareCatalog.Entry(id: String(m.id), title: m.title, detail: m.year))
            }
        }
        for (_, movies) in catalog.movies.sorted(by: { $0.key < $1.key }) {
            for m in movies where seen.insert(m.id).inserted {
                out.append(ShareCatalog.Entry(id: String(m.id), title: m.title, detail: m.year))
            }
        }
        return out.sorted(by: byTitle)
    }

    public static func tvShows(_ shows: [ShowSnapshot]) -> [ShareCatalog.Entry] {
        shows.map { ShareCatalog.Entry(id: $0.id.key, title: $0.name.isEmpty ? $0.id.key : $0.name, detail: $0.premiered.map { String($0.prefix(4)) }) }
            .sorted(by: byTitle)
    }

    static func byTitle(_ a: ShareCatalog.Entry, _ b: ShareCatalog.Entry) -> Bool {
        let c = a.title.localizedStandardCompare(b.title)
        return c == .orderedSame ? a.id < b.id : c == .orderedAscending
    }
}
