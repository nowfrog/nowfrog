/// Pages shared by the four tab stacks of the Spotifrog world (SF `src/app/(tabs)/(home,library,search,radio)`).
/// A seed carries what the tapped tile already knows, so the page draws at once (SF `src/ui/hrefs.ts`).
public enum MusicRoute: Hashable, Codable, Sendable {
    case album(id: String, seed: AlbumSummary?)
    case artist(id: String, seed: ArtistSummary?)
    /// `artistName`: under the title and as the fallback artist of the releases (SF `artist` param).
    case discography(artistId: String, ref: String, title: String, artistName: String? = nil)
    case playlist(id: Int64)
    case ytplaylist(id: String, seed: RemotePlaylistSummary?)
    case liked
    /// A generated playlist: Weekly Discoveries (`weekly`) or a Daily Mix (`daily:N`).
    case mix(id: String)
    /// A mood or genre of "Moods & genres": its YouTube Music `params` and the title in the active language.
    case mood(params: String, title: String)
    /// The Spotifrog profile (from the profile circle next to the large titles) and its Stats page.
    case profile
    case stats
    /// nowfrog: every milestone reached (with its date) and the next ones, from the Profile and Stats boards and the
    /// celebration.
    case milestones

    /// Pages whose top makes the tab bar and mini player dark (SF `tabChrome.ts` dark routes).
    public var isDarkChrome: Bool {
        switch self {
        case .album, .playlist, .ytplaylist, .liked, .mix: return true
        case .artist, .discography, .mood, .profile, .stats, .milestones: return false
        }
    }

    /// Decided from the stack, not from focus: the bar does not flip when Now Playing opens.
    public static func darkChrome(path: [MusicRoute]) -> Bool { path.last?.isDarkChrome ?? false }
}

/// A second navigation tap within 500 ms of an opening is ignored (SF `tapGuard.ts`).
public struct TapGuard: Sendable {
    public static let navigationIntervalMs: Int64 = 500
    let intervalMs: Int64
    var last: Int64?

    public init(intervalMs: Int64 = navigationIntervalMs) { self.intervalMs = intervalMs }

    public mutating func accept(_ nowMs: Int64) -> Bool {
        if let last, nowMs >= last, nowMs - last < intervalMs { return false }
        last = nowMs
        return true
    }
}
