/// Library list or grid, chosen separately for Playlists and Albums: `SF/src/core/library/layout.ts`.
public enum CollectionLayout: String, Sendable {
    case list, grid

    public static func parse(_ value: String?, filter: LayoutFilter) -> CollectionLayout {
        value.flatMap(CollectionLayout.init(rawValue:)) ?? filter.defaultLayout
    }

    public var other: CollectionLayout { self == .list ? .grid : .list }

    public static func gridRows<T>(_ items: [T], columns: Int) -> [[T]] {
        let n = max(1, columns)
        return stride(from: 0, to: items.count, by: n).map { Array(items[$0..<min($0 + n, items.count)]) }
    }
}

public enum LayoutFilter: String, CaseIterable, Sendable {
    case playlists, albums
    public var settingKey: String { "library.layout.\(rawValue)" }
    /// Playlists as a list, albums as a grid (as Apple Music).
    public var defaultLayout: CollectionLayout { self == .playlists ? .list : .grid }
}
