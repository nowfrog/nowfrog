import Foundation

/// SF core/music/charts.ts: titles of the chart playlists and the tiles of the Radio tab's "Charts".
public enum ChartTitles {
    /// Known charts, recognised by their English title prefix (case-insensitive): Italian name and the place after it.
    private static let known: [(prefix: String, name: String, where: [ChartCountry: String])] = [
        ("Top 100 Music Videos", "Top 100 video", [.IT: "Italia", .ZZ: "Mondo"]),
        ("Trending 20", "Di tendenza", [.IT: "in Italia", .ZZ: "nel mondo"]),
        ("Daily Top Music Videos", "Top video del giorno", [.IT: "in Italia", .ZZ: "nel mondo"]),
    ]

    private static func matches(_ title: String, _ prefix: String) -> Bool {
        title.jsTrimmed().lowercased().hasPrefix(prefix.lowercased())
    }

    /// Title of a chart playlist: in Italian from the table (an unknown title stays), in English YouTube's as it is.
    public static func title(_ title: String, _ country: ChartCountry, _ language: SFLanguage) -> String {
        guard language == .it, let k = known.first(where: { matches(title, $0.prefix) }) else { return title }
        return "\(k.name) \(k.where[country] ?? "")"
    }

    /// Tiles of "Charts": Italy's playlists with the titles of `title` and, last, the world Top 100 if it is a different
    /// playlist. Ids stay YouTube's ("VL…").
    public static func playlists(_ italy: Charts, _ world: Charts?, _ language: SFLanguage) -> [RemotePlaylistSummary] {
        var out: [RemotePlaylistSummary] = []
        var seen = Set<String>()
        func add(_ p: RemotePlaylistSummary, _ country: ChartCountry) {
            guard seen.insert(p.id).inserted else { return }
            var q = p
            q.title = title(p.title, country, language)
            out.append(q)
        }
        for p in italy.playlists { add(p, .IT) }
        if let top = world?.playlists.first(where: { matches($0.title, known[0].prefix) }) { add(top, .ZZ) }
        return out
    }
}
