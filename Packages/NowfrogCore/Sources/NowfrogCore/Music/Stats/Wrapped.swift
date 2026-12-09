import Foundation

// Yearly recap, Wrapped-style (SF `core/stats/wrapped.ts`): availability window, the year's data, cards to show (those
// without enough data are skipped), colours and track of every card, quiz, minutes comparison and share text. The
// stories (progress, pause, taps) are in Stories.swift. Texts are built at call time with the translator.

public enum WrappedCardKind: String, Sendable, CaseIterable, Hashable {
    case intro, minutes, artist, topArtists, quiz, track, topTracks, when, mood, discovered, skipped, topDay, final
}

/// One of the year's first 5 artists (by minutes): share of the year's minutes (0...1) and the artist's most played track.
public struct WrappedArtist: Equatable, Sendable {
    public var artist: RankedArtist
    public var share: Double
    public var topTrack: RankedTrack?
    public init(artist: RankedArtist, share: Double, topTrack: RankedTrack? = nil) {
        self.artist = artist; self.share = share; self.topTrack = topTrack
    }
    public var key: String { artist.key }
    public var name: String { artist.name }
    public var minutes: Double { artist.minutes }
}

/// Mean energy 0...1 and level of the year.
public struct WrappedMood: Equatable, Sendable {
    public var score: Double
    public var level: MoodLevel
    public var analyzedTracks: Int
    public init(score: Double, level: MoodLevel, analyzedTracks: Int) {
        self.score = score; self.level = level; self.analyzedTracks = analyzedTracks
    }
}

/// New artists of the year (outside the first `Insights.discoveryWarmupDays` of history), the first and its track.
public struct WrappedDiscovered: Equatable, Sendable {
    public var count: Int
    public var top: RankedArtist?
    public var topTrack: RankedTrack?
    public init(count: Int, top: RankedArtist? = nil, topTrack: RankedTrack? = nil) {
        self.count = count; self.top = top; self.topTrack = topTrack
    }
}

/// Day with the most minutes (local midnight) and its most played track.
public struct WrappedTopDay: Equatable, Sendable {
    public var date: Date
    public var minutes: Double
    public var track: RankedTrack?
    public init(date: Date, minutes: Double, track: RankedTrack? = nil) { self.date = date; self.minutes = minutes; self.track = track }
}

public struct WrappedData: Equatable, Sendable {
    public var year: Int
    /// First play inside the year (first year: "dal 15 novembre"); nil with plays from before or none.
    public var since: Date?
    public var totals: StatsTotals
    /// First 5 artists by minutes.
    public var artists: [WrappedArtist]
    /// First 50 tracks by counted plays (like the Stats chart): also the «Top <year>» playlist.
    public var tracks: [RankedTrack]
    /// Day band with the most minutes; nil without plays.
    public var personality: StatsBand?
    /// Most played track in the personality's band.
    public var bandTrack: RankedTrack?
    /// nil below `Insights.moodMinTracks` analysed tracks.
    public var mood: WrappedMood?
    public var discovered: WrappedDiscovered
    /// Most skipped track, if skipped at least `Insights.minSkips` times.
    public var skipped: SkippedTrack?
    /// nil without minutes.
    public var topDay: WrappedTopDay?

    public init(year: Int, since: Date?, totals: StatsTotals, artists: [WrappedArtist], tracks: [RankedTrack], personality: StatsBand?,
                bandTrack: RankedTrack? = nil, mood: WrappedMood?, discovered: WrappedDiscovered, skipped: SkippedTrack?,
                topDay: WrappedTopDay?) {
        self.year = year; self.since = since; self.totals = totals; self.artists = artists; self.tracks = tracks
        self.personality = personality; self.bandTrack = bandTrack; self.mood = mood; self.discovered = discovered
        self.skipped = skipped; self.topDay = topDay
    }
}

/// Wrapped opened from the Settings preview (`preview`) and instant (default now).
public struct WrappedPlaylistOptions: Sendable {
    public var preview: Bool
    public var now: Date?
    public init(preview: Bool = false, now: Date? = nil) { self.preview = preview; self.now = now }
}

/// The library calls of the «Top <year>» playlist (SF `PlaylistLibrary`).
public protocol WrappedPlaylistLibrary: StatsSettingsStore {
    func playlist(_ id: Int64) async throws -> PlaylistSummary?
    func createPlaylist(_ name: String) async throws -> Int64
    func addToPlaylist(_ id: Int64, _ tracks: [Track]) async throws
}

extension MusicLibrary: WrappedPlaylistLibrary {}

public enum Wrapped {
    /// First 5 artists (and tracks in the share text).
    static let top = 5
    /// Last January day showing the previous year's recap.
    static let lastJanuaryDay = 15
    /// Tracks of the «Top <year>» playlist.
    public static let playlistTracks = 50

    /// Recap year available at `now` (local time): in December the current year, from 1 to 15 January the year before,
    /// otherwise nil (the Settings preview goes through `wrappedYearFor`).
    public static func wrappedYear(_ now: Date, calendar: Calendar = .current) -> Int? {
        let p = StatsTime.ymd(now, calendar)
        if p.m == 11 { return p.y }
        if p.m == 0 && p.d <= lastJanuaryDay { return p.y - 1 }
        return nil
    }

    /// Year shown by the recap screen: without `preview` the window's (wrappedYear), nil outside; with `preview` (Settings
    /// «Anteprima del riepilogo») always the current year, also from 1 to 15 January.
    public static func wrappedYearFor(_ now: Date, preview: Bool, calendar: Calendar = .current) -> Int? {
        preview ? StatsTime.ymd(now, calendar).y : wrappedYear(now, calendar: calendar)
    }

    /// Year as text, without thousands separator ("2026", never "2,026"): for every recap text.
    public static func yearText(_ year: Int, translator: SFTranslator) -> String { translator.formats().year(year) }

    /// Name of the first-50-tracks playlist: «Top 2026». It stays in the Library.
    public static func wrappedPlaylistName(_ year: Int, translator: SFTranslator) -> String {
        translator.t("wrapped.playlistName", ["year": .string(yearText(year, translator: translator))])
    }

    /// app_state key with the id of the «Top <year>» playlist (in the backup).
    public static func wrappedPlaylistKey(_ year: Int) -> String { "\(StatsSettingKeys.wrappedPlaylistPrefix)\(year)" }

    /// The «Top <year>» playlist is remembered (key wrapped.playlist.<year>) only inside its year's window: always outside
    /// the preview; in the preview only if `year` is the window's year at `now`. Outside, the playlist is created without
    /// saving the key and the key is not read: in December the real recap creates its own, with the whole year's data.
    public static func remembersWrappedPlaylist(_ year: Int, options: WrappedPlaylistOptions = WrappedPlaylistOptions(),
                                                calendar: Calendar = .current) -> Bool {
        !options.preview || wrappedYear(options.now ?? Date(), calendar: calendar) == year
    }

    /// Saved id of the year's playlist, if the playlist still exists (deleted or invalid id: nil).
    private static func existing(_ lib: any WrappedPlaylistLibrary, _ year: Int) async throws -> (id: Int64, trackCount: Int)? {
        guard let saved = try await lib.setting(wrappedPlaylistKey(year)) else { return nil }
        // JS `Number(saved)`: an integer > 0
        let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let n = Double(trimmed), n.isFinite, n == n.rounded(), n > 0, n < 9e15 else { return nil }
        let id = Int64(n)
        guard let playlist = try await lib.playlist(id) else { return nil }
        return (id, playlist.trackCount)
    }

    /// «Top <year>» playlist already created (also at an earlier opening): its id if it still exists in the Library and
    /// has tracks; nil if never created, deleted by the user or empty (the button goes back to «Crea»).
    public static func savedWrappedPlaylist(_ lib: any WrappedPlaylistLibrary, year: Int,
                                            options: WrappedPlaylistOptions = WrappedPlaylistOptions(),
                                            calendar: Calendar = .current) async throws -> Int64? {
        if !remembersWrappedPlaylist(year, options: options, calendar: calendar) { return nil }
        // empty = adding the tracks had failed: the button goes back to «Crea» (createWrappedPlaylist fills it)
        guard let e = try await existing(lib, year), e.trackCount > 0 else { return nil }
        return e.id
    }

    /// Creates the «Top <year>» playlist with the first `playlistTracks` tracks and saves its id in app_state as soon as
    /// it is created. If the year's one exists it is returned without creating another; if it exists but is empty the
    /// tracks are added to it. Outside the year's window (preview) always creates a new playlist and saves no key.
    public static func createWrappedPlaylist(_ lib: any WrappedPlaylistLibrary, _ d: WrappedData,
                                             options: WrappedPlaylistOptions = WrappedPlaylistOptions(), translator: SFTranslator,
                                             calendar: Calendar = .current) async throws -> Int64 {
        let remember = remembersWrappedPlaylist(d.year, options: options, calendar: calendar)
        let found = remember ? try await existing(lib, d.year) : nil
        if let found, found.trackCount > 0 { return found.id }
        var id = found?.id
        if id == nil {
            let created = try await lib.createPlaylist(wrappedPlaylistName(d.year, translator: translator))
            if remember { try await lib.setSetting(wrappedPlaylistKey(d.year), String(created)) }
            id = created
        }
        let playlistId = id ?? 0
        try await lib.addToPlaylist(playlistId, d.tracks.prefix(playlistTracks).map(\.track))
        return playlistId
    }

    // MARK: data

    /// Data of the recap of `year` (local year), with the same warm-up as the Stats Discovery (warmupEnd). `now` only
    /// serves the warm-up without plays. Independent queries run together; then the tracks of artists, band, discovery
    /// and day (one query each, limit 1).
    public static func loadWrapped(_ q: any StatsQuerying, year: Int, now: Date, calendar: Calendar = .current,
                                   offsetAt: StatsOffsetAt? = nil) async throws -> WrappedData {
        let offsets = StatsTime.offsets(offsetAt, calendar)
        let period = StatsTime.periodAt(.year, StatsTime.local(year, 0, 1, calendar), calendar: calendar)
        let r = period.range
        let segs = try StatsTime.offsetSegments(r, offsetAt: offsets)
        let first = (try await q.playsStamp()).first
        let warm = StatsPage.warmupEnd(first, now: now, calendar: calendar)
        async let summaryResult = q.periodSummary(r, limit: StatsPage.topLimit)
        async let bucketsResult = q.buckets(r, segs: segs)
        async let energyResult = q.energy(r, segs: segs)
        async let discoveryResult = q.discovery(r, warmupEnd: warm)
        async let skippedResult = q.mostSkipped(r, limit: 1, minSkips: Insights.minSkips)
        let summary = try await summaryResult
        let buckets = try await bucketsResult
        let energy = try await energyResult
        let discovery = try await discoveryResult
        let skipped = try await skippedResult

        let totals = summary.totals
        let top = Array(summary.artists.prefix(Self.top))
        let band = Insights.personality(buckets.byHour)
        let day = busiestDay(buckets.byDay, calendar)
        let discovered = discovery.artists.first
        // the discovered artist is often already among the first 5: its track is reused
        let discoveredInTop = discovered.flatMap { d in top.firstIndex { $0.key == d.key } }

        async let artistTracksResult = fetchArtistTracks(q, r, top)
        async let bandTrackResult = fetchBandTrack(q, r, band, segs)
        async let dayTrackResult = fetchDayTrack(q, day, calendar)
        let artistTracks = try await artistTracksResult
        var discoveredTrack: RankedTrack?
        if let discovered {
            if let i = discoveredInTop {
                discoveredTrack = artistTracks[i]
            } else {
                discoveredTrack = try await q.topTracks(r, limit: 1, options: TopTracksOptions(artistKey: discovered.key)).first
            }
        }
        let bandTrack = try await bandTrackResult
        let dayTrack = try await dayTrackResult

        // mood: threshold on the analysed tracks and the mean energy (not on the day bands, which only serve the Stats
        // phrase), with no texts
        let overall = energy.analyzedTracks >= Insights.moodMinTracks ? energy.overall : nil
        let mood = overall.map { o -> WrappedMood in
            let score = Insights.energyScore(o.loudness, o.rms)
            return WrappedMood(score: score, level: Insights.moodLevel(score), analyzedTracks: energy.analyzedTracks)
        }
        let artists = top.enumerated().map { i, a in
            WrappedArtist(artist: a, share: totals.minutes > 0 ? min(1, a.minutes / totals.minutes) : 0, topTrack: artistTracks[i])
        }
        return WrappedData(year: year, since: StatsTime.sinceDate(period, firstPlayMs: first, calendar: calendar), totals: totals,
                           artists: artists, tracks: summary.tracks, personality: band, bandTrack: bandTrack, mood: mood,
                           discovered: WrappedDiscovered(count: discovery.artists.count, top: discovered, topTrack: discoveredTrack),
                           skipped: skipped.first, topDay: day.map { WrappedTopDay(date: $0.date, minutes: $0.minutes, track: dayTrack) })
    }

    private static func fetchArtistTracks(_ q: any StatsQuerying, _ r: StatsTimeRange, _ top: [RankedArtist]) async throws -> [RankedTrack?] {
        try await withThrowingTaskGroup(of: (Int, RankedTrack?).self) { group in
            for (i, a) in top.enumerated() {
                group.addTask { (i, try await q.topTracks(r, limit: 1, options: TopTracksOptions(artistKey: a.key)).first) }
            }
            var out = [RankedTrack?](repeating: nil, count: top.count)
            for try await (i, t) in group { out[i] = t }
            return out
        }
    }

    private static func fetchBandTrack(_ q: any StatsQuerying, _ r: StatsTimeRange, _ band: StatsBand?,
                                  _ segs: [OffsetSegment]) async throws -> RankedTrack? {
        guard let band else { return nil }
        let h = Insights.hours(band)
        let options = TopTracksOptions(hours: StatsHourWindow(from: h.from, to: h.to, segs: segs))
        return try await q.topTracks(r, limit: 1, options: options).first
    }

    private static func fetchDayTrack(_ q: any StatsQuerying, _ day: (date: Date, minutes: Double)?, _ cal: Calendar) async throws -> RankedTrack? {
        guard let day else { return nil }
        return try await q.topTracks(StatsTime.dayRange(day.date, calendar: cal), limit: 1, options: TopTracksOptions()).first
    }

    /// Local day with the most minutes (ties: the first); nil without minutes.
    static func busiestDay(_ byDay: [Int64: Double], _ cal: Calendar) -> (date: Date, minutes: Double)? {
        var best: (day: Int64, minutes: Double)?
        for (day, minutes) in byDay where minutes > 0 {
            if let b = best, !(minutes > b.minutes || (minutes == b.minutes && day < b.day)) { continue }
            best = (day, minutes)
        }
        guard let best else { return nil }
        return (StatsTime.dayToDate(best.day, calendar: cal), best.minutes)
    }

    // MARK: cards

    /// Cards to show, in the spec's order; those without enough data are skipped. Without minutes no card: the screen
    /// shows the empty state.
    public static func wrappedCards(_ d: WrappedData) -> [WrappedCardKind] {
        guard d.totals.minutes > 0 else { return [] }
        let distinctTracks = Set(d.tracks.map(\.track.id)).count
        let show: [(WrappedCardKind, Bool)] = [
            (.intro, true),
            (.minutes, true),
            (.artist, d.artists.count >= 1),
            (.topArtists, d.artists.count >= 2),
            (.quiz, distinctTracks >= Insights.quizMinTracks),
            (.track, d.tracks.count >= 1),
            (.topTracks, d.tracks.count >= 3),
            (.when, d.personality != nil),
            (.mood, (d.mood?.analyzedTracks ?? 0) >= Insights.moodMinTracks),
            (.discovered, d.discovered.count > 0),
            (.skipped, (d.skipped?.skips ?? 0) >= Insights.minSkips),
            (.topDay, (d.topDay?.minutes ?? 0) > 0),
            (.final, true),
        ]
        return show.filter(\.1).map(\.0)
    }

    /// Two aurora colours per card (the first dominant); the intro as in the mockup.
    public static let cardColors: [WrappedCardKind: [String]] = [
        .intro: ["#FF4D5E", "#7B2FF7"],
        .minutes: ["#FF8A3D", "#E8336D"],
        .artist: ["#E8336D", "#4A1FB8"],
        .topArtists: ["#1DB98A", "#1F5FD1"],
        .quiz: ["#FFC23D", "#FF5A36"],
        .track: ["#2FB8FF", "#7B2FF7"],
        .topTracks: ["#FF4DB8", "#5B2FF7"],
        .when: ["#3D5AFE", "#0B1A4A"],
        .mood: ["#22C7A9", "#7B2FF7"],
        .discovered: ["#B6F03D", "#1DA1A1"],
        .skipped: ["#FF7A59", "#8A2BE2"],
        .topDay: ["#FFB13D", "#E83A5F"],
        .final: ["#7B2FF7", "#FF4D5E"],
    ]

    /// The three choices of the "guess your #1 track" quiz: the first 3 tracks shuffled with the seed (stable between
    /// renders).
    public static func quizChoices(_ tracks: [RankedTrack], seed: UInt32) -> [Track] {
        var rnd = Palette.Mulberry32(a: seed)
        return shuffled(tracks.prefix(Insights.quizMinTracks).map(\.track)) { rnd.next() }
    }

    /// Track playing under a card; the quiz stays silent until answered. nil: silent card.
    public static func cardTrack(_ kind: WrappedCardKind, _ d: WrappedData, answered: Bool) -> Track? {
        func at(_ i: Int) -> Track? { i < d.tracks.count ? d.tracks[i].track : nil }
        func artistTrack(_ i: Int) -> Track? { i < d.artists.count ? d.artists[i].topTrack?.track : nil }
        switch kind {
        case .intro: return at(4)
        case .minutes: return at(3)
        case .artist: return artistTrack(0)
        case .topArtists: return artistTrack(1)
        case .quiz: return answered ? at(0) : nil
        case .track: return at(0)
        case .topTracks: return at(2)
        case .when: return d.bandTrack?.track
        case .mood: return at(1)
        case .discovered: return d.discovered.topTrack?.track
        case .skipped: return d.skipped?.track
        case .topDay: return d.topDay?.track?.track
        case .final: return at(0)
        }
    }

    /// Minutes of a TV episode, of a Milan–Rome train (3 h) and of a day.
    static let episodeMin = 45.0
    static let trainMin = 180.0
    static let dayMin = 1440.0

    private static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    /// Fun comparison of the year's minutes; nil below one episode.
    public static func minutesComparison(_ minutes: Double, translator: SFTranslator) -> String? {
        guard minutes >= episodeMin else { return nil }
        if minutes < trainMin {
            return translator.t("wrapped.compare.episodes", ["count": .number(jsRound(minutes / episodeMin))])
        }
        if minutes < dayMin {
            return translator.t("wrapped.compare.trains", ["count": .number(jsRound(minutes / trainMin))])
        }
        return translator.t("wrapped.compare.days", ["count": .number((minutes / dayMin).rounded(.down))])
    }

    /// Personality name (Mattiniero, Nottambulo...): the same names as the Stats.
    public static func personalityName(_ b: StatsBand, translator: SFTranslator) -> String {
        translator.t("stats.personality.\(b.rawValue)")
    }

    /// "Title – Artist, Artist" (only the title without artists).
    static func trackLine(_ track: Track, _ tr: SFTranslator) -> String {
        if track.artists.isEmpty { return track.title }
        return tr.t("wrapped.share.trackLine", ["title": .string(track.title), "artists": .string(track.artists.joined(separator: ", "))])
    }

    /// Share text (fallback of the image): year (with "dal 15 novembre" in the first year), minutes, artist and track of
    /// the year, first 5 artists and first 5 tracks. No profile name nor other data.
    public static func wrappedShareText(_ d: WrappedData, translator tr: SFTranslator, calendar: Calendar = .current) -> String {
        // the year as text: a number in the parameters would go through the formats ("2,026")
        let year = yearText(d.year, translator: tr)
        var lines: [String] = []
        if let since = d.since {
            let date = tr.formats(timeZone: calendar.timeZone).dayMonth(since, withYear: false)
            lines.append(tr.t("wrapped.share.titleSince", ["year": .string(year), "date": .string(date)]))
        } else {
            lines.append(tr.t("wrapped.share.title", ["year": .string(year)]))
        }
        lines.append(tr.t("wrapped.share.minutes", ["count": .number(jsRound(d.totals.minutes))]))
        if let artist = d.artists.first { lines.append(tr.t("wrapped.share.artist", ["name": .string(artist.name)])) }
        if let track = d.tracks.first { lines.append(tr.t("wrapped.share.track", ["track": .string(trackLine(track.track, tr))])) }
        func list(_ title: String, _ names: [String]) {
            if names.isEmpty { return }
            lines += ["", title]
            lines += names.enumerated().map { i, name in tr.t("wrapped.share.item", ["rank": .string(String(i + 1)), "name": .string(name)]) }
        }
        list(tr.t("wrapped.share.topArtists"), d.artists.prefix(Self.top).map(\.name))
        list(tr.t("wrapped.share.topTracks"), d.tracks.prefix(Self.top).map { trackLine($0.track, tr) })
        return lines.joined(separator: "\n")
    }
}

extension MusicLibrary {
    /// `Wrapped.savedWrappedPlaylist` on this library.
    public func savedWrappedPlaylist(year: Int, options: WrappedPlaylistOptions = WrappedPlaylistOptions(),
                                     calendar: Calendar = .current) async throws -> Int64? {
        try await Wrapped.savedWrappedPlaylist(self, year: year, options: options, calendar: calendar)
    }

    /// `Wrapped.createWrappedPlaylist` on this library.
    public func createWrappedPlaylist(_ d: WrappedData, options: WrappedPlaylistOptions = WrappedPlaylistOptions(),
                                      translator: SFTranslator, calendar: Calendar = .current) async throws -> Int64 {
        try await Wrapped.createWrappedPlaylist(self, d, options: options, translator: translator, calendar: calendar)
    }
}
