import Foundation

/// The stats queries the page, milestones, profile and Wrapped read (SF passes `Pick<StatsQueries, ...>`): one protocol so
/// tests can wrap the real queries and count calls. `StatsQueries` is the app's implementation.
public protocol StatsQuerying: Sendable {
    func playBounds() async throws -> PlayBounds?
    func playsStamp() async throws -> PlaysStamp
    func totals(_ r: StatsTimeRange) async throws -> StatsTotals
    func buckets(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsBuckets
    func topArtists(_ r: StatsTimeRange, limit: Int) async throws -> [RankedArtist]
    func topTracks(_ r: StatsTimeRange, limit: Int, options: TopTracksOptions) async throws -> [RankedTrack]
    func periodSummary(_ r: StatsTimeRange, limit: Int) async throws -> StatsPeriodSummary
    func firstPlays(_ keys: [String]) async throws -> [String: Int64]
    func discovery(_ r: StatsTimeRange, warmupEnd: Int64) async throws -> StatsDiscovery
    func comebacks(_ r: StatsTimeRange, minGapMs: Int64) async throws -> [Comeback]
    func loops(_ r: StatsTimeRange, minPlays: Int, windowMs: Int64) async throws -> [LoopTrack]
    func mostSkipped(_ r: StatsTimeRange, limit: Int, minSkips: Int) async throws -> [SkippedTrack]
    func activeDays(_ segs: [OffsetSegment]) async throws -> [Int64]
    func energy(_ r: StatsTimeRange, segs: [OffsetSegment]) async throws -> StatsEnergy
    func moodListening(_ r: StatsTimeRange) async throws -> [MoodListening]
    func palettes(_ urls: [String]) async throws -> [[String]]
    func milestoneCounts(_ segs: [OffsetSegment]) async throws -> MilestoneCounts
}

extension StatsQueries: StatsQuerying {}

/// App settings (app_state) read and written by the milestones and Wrapped (SF `Pick<Library, 'getSetting' | 'setSetting'>`).
public protocol StatsSettingsStore: Sendable {
    func setting(_ key: String) async throws -> String?
    func setSetting(_ key: String, _ value: String) async throws
}

/// Favorites and playlists right now (SF `Pick<Library, 'collectionCounts'>`).
public protocol CollectionCounting: Sendable {
    func collectionCounts() async throws -> CollectionCounts
}

extension MusicLibrary: StatsSettingsStore, CollectionCounting {}

/// app_state keys of the stats (SF `SETTING_*` of library.ts); all are in the backup (`SpotifrogBackup.settingKeys`).
public enum StatsSettingKeys {
    public static let milestonesSeen = "stats.milestonesSeen"
    public static let milestonesPending = "stats.milestonesPending"
    public static let milestonesCatalog = "milestones.catalog"
    public static let milestoneNotifications = "stats.milestoneNotifications"
    /// nowfrog only (not in the Spotifrog backup, whose format stays as it is): when each milestone was reached,
    /// `MilestoneHistory`. A restored backup gets its reached milestones back with an unknown date.
    public static let milestonesReachedAt = "stats.milestonesReachedAt"
    public static let wrappedPlaylistPrefix = "wrapped.playlist."
}

/// UTC offset at an instant (ms → ms), the SF `offsetAt` parameter. nil = the calendar's time zone.
public typealias StatsOffsetAt = @Sendable (Int64) -> Int64

extension StatsTime {
    /// `offsetAt`, or the offset of `calendar`'s time zone.
    static func offsets(_ offsetAt: StatsOffsetAt?, _ calendar: Calendar) -> StatsOffsetAt {
        if let offsetAt { return offsetAt }
        let tz = calendar.timeZone
        return { localOffsetMs($0, timeZone: tz) }
    }

    /// Local day number of `now` with the offset of that instant.
    static func today(_ now: Date, _ offsetAt: StatsOffsetAt) -> Int64 {
        let n = ms(now)
        return localDay(n, offsetMs: offsetAt(n))
    }
}

/// Text helpers shared by the stats (SF `core/text.ts`).
public enum StatsText {
    /// SF `/\p{Extended_Pictographic}/`: emoji-like scalars outside ASCII (digits, `#` and `*` have the emoji property too).
    static func isPictographic(_ s: Unicode.Scalar) -> Bool {
        s.value > 0x7F && s.properties.isEmoji && !s.properties.isEmojiModifier && !(0x1F1E6...0x1F1FF).contains(s.value)
    }

    public static func containsPictographic(_ text: String) -> Bool { text.unicodeScalars.contains(where: isPictographic) }

    /// Text without emoji (an emoji, its variation selector and the spaces after it), trimmed: for VoiceOver labels.
    public static func withoutEmoji(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if isPictographic(scalars[i]) {
                i += 1
                if i < scalars.count, scalars[i].value == 0xFE0F { i += 1 }
                while i < scalars.count, scalars[i].properties.isWhitespace { i += 1 }
                continue
            }
            out.append(scalars[i])
            i += 1
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
