import AppIntents
import SwiftUI
import WidgetKit
import NowfrogCore

// The music widgets. Home Screen: Quick Play (small: one tap starts Liked Songs shuffled, the last playlist or the
// weekly mix), Playlists (medium 4, large 8), Jump back in and Your Mixes (medium) and Listening (small: minutes
// today and this week, the week's top artist); the big Now Playing is the "Now Playing" widget's large size
// (`NowPlayingLargeView`). Lock Screen: Play/Pause (circular), "♪ title — artist" (inline) and Quick Play
// (rectangular). Control Center: "Play Liked Songs" and "Play/Pause nowfrog".
//
// They read the sidecar's `musicShelf` and `nowPlaying` (written by the app's `WidgetPublisher`) and draw the widget
// themes like every other kind (`NewShell`, `NewLook`). The play buttons are audio playback intents the app runs
// without opening (`PlayMusicSourceIntent`); an album tile runs `OpenAndPlayMusicIntent`, which opens nowfrog and plays
// it there. No `nowfrog://` link starts playback (links only navigate).

enum MusicKind: String, CaseIterable, Sendable {
    case quickPlay, playlists, jumpBackIn, mixes, stats, lockMusic

    var kindID: String {
        self == .lockMusic ? WidgetContainer.musicLockKind : "com.nowfrog.widgets.music." + rawValue
    }

    var displayName: String {
        switch self {
        case .quickPlay: return "Quick Play"
        case .playlists: return "Playlists"
        case .jumpBackIn: return "Jump Back In"
        case .mixes: return "Your Mixes"
        case .stats: return "Listening"
        case .lockMusic: return "Music Controls"
        }
    }

    var summary: String {
        switch self {
        case .quickPlay: return "One tap starts your music without opening nowfrog: Liked Songs, your last playlist or the weekly mix."
        case .playlists: return "Your playlists' covers: tap one to play it. Pick them, or show the most played or the latest."
        case .jumpBackIn: return "The albums and playlists you played lately. Tap one to start it again."
        case .mixes: return "Your Weekly Discoveries and Daily Mixes, each with a play button."
        case .stats: return "Minutes listened today and this week, and your top artist."
        case .lockMusic: return "Play and pause, or what's playing in one line."
        }
    }

    var families: [WidgetFamily] {
        switch self {
        case .quickPlay: return [.systemSmall, .accessoryRectangular]
        case .playlists: return [.systemMedium, .systemLarge]
        case .jumpBackIn, .mixes: return [.systemMedium]
        case .stats: return [.systemSmall]
        case .lockMusic: return [.accessoryCircular, .accessoryInline]
        }
    }

    var symbol: String {
        switch self {
        case .quickPlay: return "play.circle"
        case .playlists: return "music.note.list"
        case .jumpBackIn: return "clock.arrow.circlepath"
        case .mixes: return "sparkles"
        case .stats: return "headphones"
        case .lockMusic: return "playpause"
        }
    }
}

// MARK: - Settings

/// What Quick Play starts.
enum QuickPlaySourceOption: String, AppEnum, Sendable {
    case liked, lastPlaylist, weekly

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Source" }

    static var caseDisplayRepresentations: [QuickPlaySourceOption: DisplayRepresentation] {
        [.liked: "Liked Songs, shuffled", .lastPlaylist: "Last played playlist", .weekly: "Weekly mix"]
    }

    var pick: WidgetMusicPicks.QuickSource {
        switch self {
        case .liked: return .liked
        case .lastPlaylist: return .lastPlaylist
        case .weekly: return .weekly
        }
    }
}

struct QuickPlayWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Quick Play" }
    static var description: IntentDescription { IntentDescription("Choose what one tap plays, and the theme.") }

    @Parameter(title: "Theme", default: .appDefault)
    var style: WidgetStyleOption

    @Parameter(title: "Plays", default: .liked)
    var source: QuickPlaySourceOption

    init() {}
}

/// The Playlists widget's order when no playlist (or not enough) is picked.
enum PlaylistOrderOption: String, AppEnum, Sendable {
    case mostPlayed, recent

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Order" }

    static var caseDisplayRepresentations: [PlaylistOrderOption: DisplayRepresentation] {
        [.mostPlayed: "Most played", .recent: "Played lately"]
    }

    var order: WidgetMusicPicks.Order { self == .recent ? .recent : .mostPlayed }
}

/// A playlist (or Liked Songs) to pick in Edit Widget: the ones the app wrote into the sidecar.
struct MusicPlaylistEntity: AppEntity, Sendable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Playlist" }
    static var defaultQuery: MusicPlaylistQuery { MusicPlaylistQuery() }

    /// The source token (`WidgetMusicSource`).
    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MusicPlaylistQuery: EntityQuery, Sendable {
    private func all() -> [MusicPlaylistEntity] {
        guard let shelf = WidgetStore.sidecar().value?.musicShelf else { return [] }
        return ([shelf.liked].compactMap { $0 } + shelf.playlists).map { MusicPlaylistEntity(id: $0.id, name: $0.title) }
    }

    func entities(for identifiers: [String]) async throws -> [MusicPlaylistEntity] {
        let known = Dictionary(all().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return identifiers.compactMap { known[$0] }
    }

    func suggestedEntities() async throws -> [MusicPlaylistEntity] { all() }
}

struct PlaylistsWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Playlists" }
    static var description: IntentDescription {
        IntentDescription("Pick the playlists to show, or let the widget show the most played or the latest.")
    }

    @Parameter(title: "Theme", default: .appDefault)
    var style: WidgetStyleOption

    @Parameter(title: "Show", default: .mostPlayed)
    var order: PlaylistOrderOption

    @Parameter(title: "Playlists")
    var playlists: [MusicPlaylistEntity]?

    init() {}
}

// MARK: - Timeline

struct MusicEntry: TimelineEntry {
    let date: Date
    let sidecar: WidgetSidecar
    /// False until the app has written the sidecar once.
    let hasData: Bool
    var theme: WidgetThemeID = WidgetThemes.defaultTheme
    var quick: WidgetMusicPicks.QuickSource = .liked
    var order: WidgetMusicPicks.Order = .mostPlayed
    var chosen: [String] = []

    var shelf: WidgetMusicShelf? { sidecar.musicShelf }

    /// What Quick Play starts at this entry.
    var quickPick: WidgetMusicCollection { WidgetMusicPicks.quickPlay(quick, shelf: shelf) }
}

enum MusicTimeline {
    /// The sidecar as it is, again at midnight (the day's minutes start over) and hourly for the themes that follow
    /// the time of day. The app reloads the music widgets whenever the shelf or the track changes.
    static func entries(_ kind: MusicKind, style: WidgetStyleOption, quick: WidgetMusicPicks.QuickSource = .liked,
                        order: WidgetMusicPicks.Order = .mostPlayed, chosen: [String] = []) -> Timeline<MusicEntry> {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let theme = WidgetThemeRegistry.resolve(style)
        let loaded = WidgetStore.sidecar()
        let read = loaded.value
        let sidecar = read ?? WidgetSidecar(generatedAt: now)
        var dates = [now, WidgetTimeline.nextMidnight(after: now, calendar: cal)]
        if !kind.families.contains(where: \.isMusicAccessory) || kind == .quickPlay,
           WidgetThemes.info(theme).traits.changesByHour {
            dates = WidgetAurora.hourlyDates(dates, now: now, calendar: cal)
        }
        // Quick Play always has something to start (Liked Songs, shuffled): never the "Open nowfrog" page
        let entries = dates.prefix(30).map {
            MusicEntry(date: $0, sidecar: sidecar, hasData: read != nil || kind == .quickPlay, theme: theme, quick: quick,
                       order: order, chosen: chosen)
        }
        let names = (read?.musicShelf?.imageNames ?? []).union([read?.nowPlaying?.image, read?.lastPlayed?.image].compactMap { $0 })
        let locked = !WidgetPictureCheck.check(names, kind: "music." + kind.rawValue).locked.isEmpty
        let policy: TimelineReloadPolicy = loaded.origin == .live && !locked
            ? .atEnd
            : .after(now.addingTimeInterval(read == nil ? WidgetFallback.retryEmptyAfter
                                            : (locked ? WidgetPictureCheck.retryAfter : WidgetFallback.retryAfter)))
        return Timeline(entries: Array(entries), policy: policy)
    }

    static func current(_ kind: MusicKind, style: WidgetStyleOption, isPreview: Bool,
                        quick: WidgetMusicPicks.QuickSource = .liked, order: WidgetMusicPicks.Order = .mostPlayed,
                        chosen: [String] = []) -> MusicEntry {
        var e = entries(kind, style: style, quick: quick, order: order, chosen: chosen).entries.first
            ?? MusicEntry(date: Date(), sidecar: WidgetSidecar(generatedAt: Date()), hasData: false)
        if isPreview && e.shelf == nil { e = sample(quick: quick, order: order) }
        e.theme = WidgetThemeRegistry.resolve(style)
        return e
    }

    /// Made-up content for the gallery: no pictures (titled tiles).
    static func sample(quick: WidgetMusicPicks.QuickSource = .liked, order: WidgetMusicPicks.Order = .mostPlayed) -> MusicEntry {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        func c(_ source: WidgetMusicSource, _ kind: WidgetMusicCollection.Kind, _ title: String, _ subtitle: String,
               plays: Int = 0) -> WidgetMusicCollection {
            WidgetMusicCollection(id: source.token, kind: kind, title: title, subtitle: subtitle, plays: plays, link: source.link)
        }
        var s = WidgetSidecar(generatedAt: now)
        let playlists = [c(.playlist(1), .playlist, "Roadtrip", "42 songs", plays: 30),
                         c(.playlist(2), .playlist, "Deep Focus", "18 songs", plays: 12),
                         c(.playlist(3), .playlist, "Sunday Morning", "25 songs", plays: 8),
                         c(.playlist(4), .playlist, "Running", "31 songs", plays: 5)]
        let mixes = [c(.weekly, .mix, "Weekly Discoveries", "30 songs"), c(.mix("daily:1"), .mix, "Mix 1", "Massive Attack, Portishead"),
                     c(.mix("daily:2"), .mix, "Mix 2", "Queen, David Bowie")]
        s.musicShelf = WidgetMusicShelf(
            liked: c(.liked, .liked, "Liked Songs", "312 songs", plays: 20), playlists: playlists,
            recents: [c(.album("a"), .album, "Mezzanine", "Massive Attack"), playlists[1], mixes[0], playlists[0]],
            mixes: mixes,
            stats: WidgetMusicStats(day: cal.startOfDay(for: now), weekStart: WidgetMusicStats.weekStart(now, calendar: cal),
                                    todayMinutes: 47, weekMinutes: 312, topArtist: "Massive Attack"))
        s.nowPlaying = WidgetNowPlaying(title: "Teardrop", artist: "Massive Attack", isPlaying: true,
                                        link: WidgetSnapshotBuilder.musicLink, duration: 330, elapsed: 95, shuffle: false)
        return MusicEntry(date: now, sidecar: s, hasData: true, quick: quick, order: order)
    }
}

/// Every music kind configured by the theme only.
struct MusicStyleProvider: AppIntentTimelineProvider {
    let kind: MusicKind

    func placeholder(in context: Context) -> MusicEntry { MusicTimeline.sample() }

    func snapshot(for configuration: StyleWidgetIntent, in context: Context) async -> MusicEntry {
        MusicTimeline.current(kind, style: configuration.style, isPreview: context.isPreview)
    }

    func timeline(for configuration: StyleWidgetIntent, in context: Context) async -> Timeline<MusicEntry> {
        MusicTimeline.entries(kind, style: configuration.style)
    }
}

struct QuickPlayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MusicEntry { MusicTimeline.sample() }

    func snapshot(for configuration: QuickPlayWidgetIntent, in context: Context) async -> MusicEntry {
        MusicTimeline.current(.quickPlay, style: configuration.style, isPreview: context.isPreview, quick: configuration.source.pick)
    }

    func timeline(for configuration: QuickPlayWidgetIntent, in context: Context) async -> Timeline<MusicEntry> {
        MusicTimeline.entries(.quickPlay, style: configuration.style, quick: configuration.source.pick)
    }
}

struct PlaylistsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MusicEntry { MusicTimeline.sample() }

    func snapshot(for configuration: PlaylistsWidgetIntent, in context: Context) async -> MusicEntry {
        MusicTimeline.current(.playlists, style: configuration.style, isPreview: context.isPreview,
                              order: configuration.order.order, chosen: (configuration.playlists ?? []).map(\.id))
    }

    func timeline(for configuration: PlaylistsWidgetIntent, in context: Context) async -> Timeline<MusicEntry> {
        MusicTimeline.entries(.playlists, style: configuration.style, order: configuration.order.order,
                              chosen: (configuration.playlists ?? []).map(\.id))
    }
}

// MARK: - Widgets

struct QuickPlayWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: MusicKind.quickPlay.kindID, intent: QuickPlayWidgetIntent.self, provider: QuickPlayProvider()) { entry in
            MusicWidgetView(kind: .quickPlay, entry: entry)
        }
        .configurationDisplayName(MusicKind.quickPlay.displayName)
        .description(MusicKind.quickPlay.summary)
        .supportedFamilies(MusicKind.quickPlay.families)
    }
}

struct PlaylistsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: MusicKind.playlists.kindID, intent: PlaylistsWidgetIntent.self, provider: PlaylistsProvider()) { entry in
            MusicWidgetView(kind: .playlists, entry: entry)
        }
        .configurationDisplayName(MusicKind.playlists.displayName)
        .description(MusicKind.playlists.summary)
        .supportedFamilies(MusicKind.playlists.families)
    }
}

extension MusicKind {
    /// Jump back in, Your Mixes, Listening and the Lock Screen controls: the theme is their only setting.
    @MainActor var styleConfiguration: some WidgetConfiguration {
        AppIntentConfiguration(kind: kindID, intent: StyleWidgetIntent.self, provider: MusicStyleProvider(kind: self)) { entry in
            MusicWidgetView(kind: self, entry: entry)
        }
        .configurationDisplayName(displayName)
        .description(summary)
        .supportedFamilies(families)
    }
}

struct JumpBackInWidget: Widget { var body: some WidgetConfiguration { MusicKind.jumpBackIn.styleConfiguration } }
struct YourMixesWidget: Widget { var body: some WidgetConfiguration { MusicKind.mixes.styleConfiguration } }
struct ListeningWidget: Widget { var body: some WidgetConfiguration { MusicKind.stats.styleConfiguration } }
struct MusicLockWidget: Widget { var body: some WidgetConfiguration { MusicKind.lockMusic.styleConfiguration } }

// MARK: - Control Center

/// "Play Liked Songs": shuffles Liked Songs in the app, without opening it.
struct PlayLikedControl: ControlWidget {
    static let kind = "com.nowfrog.controls.playLiked"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: PlayMusicSourceIntent(.liked)) {
                Label("Liked Songs", systemImage: "heart.circle.fill")
            }
        }
        .displayName("Play Liked Songs")
        .description("Shuffles your Liked Songs in nowfrog Music.")
    }
}

/// Whether Music plays, as the app last wrote it.
struct MusicPlayingValueProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        WidgetStore.sidecar().value?.nowPlaying?.isPlaying ?? false
    }
}

/// "Play/Pause nowfrog": the same intent as the widgets' button (the app reloads it when the state changes).
struct PlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WidgetContainer.playPauseControlKind, provider: MusicPlayingValueProvider()) { playing in
            ControlWidgetButton(action: ToggleMusicPlaybackIntent()) {
                Label(playing ? "Pause nowfrog" : "Play nowfrog", systemImage: playing ? "pause.fill" : "play.fill")
            }
        }
        .displayName("Play/Pause nowfrog")
        .description("Plays or pauses nowfrog Music.")
    }
}

/// Every music widget and control (a bundle block holds at most ten).
struct MusicWidgets: WidgetBundle {
    var body: some Widget {
        QuickPlayWidget()
        PlaylistsWidget()
        JumpBackInWidget()
        YourMixesWidget()
        ListeningWidget()
        MusicLockWidget()
        PlayLikedControl()
        PlayPauseControl()
    }
}

extension WidgetFamily {
    /// The Lock Screen families.
    var isMusicAccessory: Bool { self == .accessoryCircular || self == .accessoryRectangular || self == .accessoryInline }
}
