import Foundation

/// SF radioTab.ts: the Radio tab's sections.
public enum RadioTab {
    /// Circles of "From your artists".
    public static let artistsMax = 12

    private struct Candidate { var artist: ArtistSummary; var followed: Bool }

    /// Followed (in their order) then most played not already followed, no duplicates nor artists without id.
    private static func candidates(_ followed: [ArtistSummary], _ top: [ArtistPlays]) -> [Candidate] {
        var out: [Candidate] = []
        var seen = Set<String>()
        for a in followed where seen.insert(a.id).inserted { out.append(Candidate(artist: a, followed: true)) }
        for t in top {
            guard let id = t.artistId, !id.isEmpty, seen.insert(id).inserted else { continue }
            out.append(Candidate(artist: ArtistSummary(id: id, name: t.name), followed: false))
        }
        return out
    }

    /// Artists of "From your artists": first the followed (in their order), then the most played not already
    /// followed, at most `max`. Artists without id are skipped (the artist radio needs it). The photo is the saved one
    /// or the one asked to YouTube (`photos`, see RemoteImages); a listened artist shows only with a photo, a followed
    /// one always.
    public static func radioArtists(followed: [ArtistSummary], top: [ArtistPlays], photos: [String: String?] = [:],
                                    max: Int = artistsMax) -> [ArtistSummary] {
        var out: [ArtistSummary] = []
        for c in candidates(followed, top) {
            if out.count >= max { break }
            let url = c.artist.artworkUrl ?? (photos[c.artist.id] ?? nil)
            if !c.followed && url == nil { continue }
            out.append(ArtistSummary(id: c.artist.id, name: c.artist.name, artworkUrl: url))
        }
        return out
    }

    /// Artists of "From your artists" without a saved photo, in order: the photos to ask YouTube for.
    public static func radioArtistPhotoKeys(followed: [ArtistSummary], top: [ArtistPlays]) -> [String] {
        candidates(followed, top).filter { $0.artist.artworkUrl == nil }.map(\.artist.id)
    }

    /// Tiles of "For every moment": dictionary key of the name and YouTube Music mood (English title) the radio
    /// starts from.
    private static let moments: [(key: String, mood: String)] = [
        ("radio.moment.focus", "Focus"),
        ("radio.moment.workout", "Workout"),
        ("radio.moment.chill", "Chill"),
        ("radio.moment.party", "Party"),
    ]

    public struct MomentStation: Equatable, Sendable {
        /// Tile name in the active language (also the radio's title).
        public var title: String
        /// `params` of the YouTube Music mood (RadioSeed.mood).
        public var params: String
        public init(title: String, params: String) { self.title = title; self.params = params }
    }

    /// Available moments, in tile order, with the `params` of the mood found among the categories (English title, only
    /// the 'mood' group). A moment whose mood is missing is hidden.
    public static func momentStations(_ categories: [MoodCategory], _ tr: SFTranslator) -> [MomentStation] {
        moments.compactMap { m in
            guard let found = categories.first(where: { $0.group == .mood && $0.title.jsTrimmed().lowercased() == m.mood.lowercased() }) else { return nil }
            return MomentStation(title: tr.t(m.key), params: found.params)
        }
    }

    /// A category with its title in the active language (moodTitle).
    public struct MoodTile: Equatable, Sendable {
        public var title: String
        public var params: String
        public init(title: String, params: String) { self.title = title; self.params = params }
    }

    /// Categories of "Moods and genres" split in the two groups, with titles in the active language.
    public static func moodGroups(_ categories: [MoodCategory], _ tr: SFTranslator) -> (moods: [MoodTile], genres: [MoodTile]) {
        let tile = { (c: MoodCategory) in MoodTile(title: moodTitle(c.title, tr.language), params: c.params) }
        return (categories.filter { $0.group == .mood }.map(tile), categories.filter { $0.group == .genre }.map(tile))
    }
}
