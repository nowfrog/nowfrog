import AppIntents
import Foundation
import NowfrogCore

// The music widgets' buttons (Quick Play, Playlists, Jump back in, Your Mixes, the big Now Playing, the Lock Screen
// and Control Center). Compiled into the app and the widget extension (the buttons need the types); as audio
// playback intents the system runs them in the app, which starts the same player the Music screens use, without
// opening nowfrog. What plays without opening it: Liked Songs (shuffled), the library's playlists and the saved
// mixes (their tracks are on the phone; a stream not downloaded still loads from YouTube in the app). An album
// needs its YouTube page first, so its tile runs `OpenAndPlayMusicIntent`, which opens nowfrog and plays it there.
// No public URL starts playback: `nowfrog://open/music/<token>` only navigates (`WidgetMusicPlayback.navigate`), and
// every intent plays only what is in the library or among the recents (`WidgetMusicShelf.allowsAutoplay`).

/// Starts a source (`WidgetMusicSource` token): Liked Songs shuffled, a playlist, a mix, the last playlist.
struct PlayMusicSourceIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play in nowfrog Music" }
    static var description: IntentDescription { IntentDescription("Starts a playlist, a mix or Liked Songs in nowfrog Music.") }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Source")
    var source: String

    #if !NOWFROG_WIDGET_EXTENSION
    @Dependency private var env: AppEnvironment
    #endif

    init() {}

    init(_ source: WidgetMusicSource) {
        self.source = source.token
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOWFROG_WIDGET_EXTENSION
        guard let s = WidgetMusicSource(token: source) else { throw NowfrogIntentError("Nothing to play.") }
        try await WidgetMusicPlayback.play(s, env: env)
        #endif
        return .result()
    }
}

/// An album tile (Jump back in): opens nowfrog on Music and starts the album there (its track list comes from
/// YouTube, which a background intent shouldn't wait for).
struct OpenAndPlayMusicIntent: AppIntent {
    static var title: LocalizedStringResource { "Open and Play in nowfrog Music" }
    static var description: IntentDescription { IntentDescription("Opens nowfrog Music and plays an album you played lately.") }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "Source")
    var source: String

    #if !NOWFROG_WIDGET_EXTENSION
    @Dependency private var env: AppEnvironment
    #endif

    init() {}

    init(_ source: WidgetMusicSource) {
        self.source = source.token
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOWFROG_WIDGET_EXTENSION
        guard let s = WidgetMusicSource(token: source) else { throw NowfrogIntentError("Nothing to play.") }
        env.openMusic()
        do {
            try await WidgetMusicPlayback.play(s, env: env, wait: false)
        } catch {
            // the app is open: say it there, and show the page instead
            env.music?.ui.toast.show((error as? NowfrogIntentError)?.message ?? "Couldn't start it.",
                                     symbol: "exclamationmark.triangle")
            if let route = s.route { env.music?.ui.open(route) }
        }
        #endif
        return .result()
    }
}

/// Now Playing's button when the player is empty (nowfrog restarted): the track played last, from where it stopped,
/// in the source it played from when a widget may start that source (`WidgetMusicShelf.allowsAutoplay`), else in
/// Liked Songs when it is liked, else Liked Songs shuffled. Runs in the app without opening it.
struct ResumeLastPlayedIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Resume nowfrog Music" }
    static var description: IntentDescription { IntentDescription("Plays the track you played last in nowfrog Music.") }
    static var isDiscoverable: Bool { false }

    #if !NOWFROG_WIDGET_EXTENSION
    @Dependency private var env: AppEnvironment
    #endif

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOWFROG_WIDGET_EXTENSION
        try await WidgetMusicPlayback.resumeLast(env: env)
        #endif
        return .result()
    }
}

/// Next, Previous and Shuffle on the big Now Playing widget.
struct MusicTransportIntent: AudioPlaybackIntent {
    enum Action: String, AppEnum {
        case next, previous, shuffle

        static var typeDisplayRepresentation: TypeDisplayRepresentation { "Action" }
        static var caseDisplayRepresentations: [Action: DisplayRepresentation] {
            [.next: "Next", .previous: "Previous", .shuffle: "Shuffle"]
        }
    }

    static var title: LocalizedStringResource { "Music Control" }
    static var description: IntentDescription { IntentDescription("Next, previous or shuffle in nowfrog Music.") }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Action")
    var action: Action

    #if !NOWFROG_WIDGET_EXTENSION
    @Dependency private var env: AppEnvironment
    #endif

    init() {}

    init(_ action: Action) {
        self.action = action
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOWFROG_WIDGET_EXTENSION
        guard let music = await env.ensureMusic() else {
            throw NowfrogIntentError("Music isn't ready. Open nowfrog › Music once.")
        }
        let before = music.state
        switch action {
        case .next: music.next()
        case .previous: music.previous()
        case .shuffle: await music.player.setShuffle(!before.queue.shuffle)
        }
        // the player answers within a moment; then the widget gets the new state at once
        for _ in 0..<10 where music.state.queue.current?.id == before.queue.current?.id
            && music.state.queue.shuffle == before.queue.shuffle && music.state.status == before.status {
            try? await Task.sleep(for: .milliseconds(100))
        }
        WidgetPublisher.shared.start(env)
        WidgetPublisher.shared.publish("music button")
        #endif
        return .result()
    }
}

#if !NOWFROG_WIDGET_EXTENSION
/// Starts what a music widget asked for, in the player the Music screens use.
@MainActor
enum WidgetMusicPlayback {
    /// How long a widget's tap waits for the first sound: the app stays awake meanwhile (an audio playback intent
    /// keeps running while it plays, not while a stream loads).
    static let waitForSound: Duration = .seconds(20)

    static func play(_ source: WidgetMusicSource, env: AppEnvironment, wait: Bool = true) async throws {
        guard let music = await env.ensureMusic() else {
            throw NowfrogIntentError("Music isn't ready. Open nowfrog › Music once.")
        }
        guard await allowed(source, music: music) else {
            throw NowfrogIntentError("That isn't in your library or among what you played lately.")
        }
        let (tracks, context) = try await load(source, music: music)
        guard !tracks.isEmpty else { throw NowfrogIntentError("\(context.title) is empty.") }
        let shuffle = source.shuffles
        await music.player.play(tracks, startAt: shuffle ? Int.random(in: 0..<tracks.count) : 0, context: context, shuffle: shuffle)
        if wait {
            let deadline = ContinuousClock.now + waitForSound
            while music.state.status == .loading || music.state.status == .idle, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(200))
            }
            if music.state.status == .error {
                throw NowfrogIntentError(music.state.errorMessage ?? "\(context.title) couldn't start.")
            }
        }
        WidgetPublisher.shared.start(env)
        WidgetPublisher.shared.publish("music button")
        WidgetMusicShelfSource.shared.refreshSoon(env)
    }

    /// The player still has its track: play it. Else the last played one (`ResumeLastPlayedIntent`).
    static func resumeLast(env: AppEnvironment) async throws {
        guard let music = await env.ensureMusic() else {
            throw NowfrogIntentError("Music isn't ready. Open nowfrog › Music once.")
        }
        if music.state.queue.current != nil {
            if music.state.status != .playing { music.togglePlayPause() }
            await settle(music)
            WidgetPublisher.shared.start(env)
            WidgetPublisher.shared.publish("music button")
            return
        }
        WidgetMusicShelfSource.shared.start(env)
        guard let last = WidgetMusicShelfSource.shared.lastPlayed else {
            try await play(.liked, env: env)
            return
        }
        // the source it played from, only if a widget may start it; else Liked Songs, at this track if it is liked
        var tracks: [Track] = []
        var context = PlayContext(type: .liked, title: SFText.t("tabs.liked"))
        var index: Int?
        if let s = last.source.flatMap(WidgetMusicSource.init(token:)), s.playsWithoutOpening, s != .lastPlaylist,
           await allowed(s, music: music), let loaded = try? await load(s, music: music) {
            tracks = loaded.0
            context = loaded.1
            index = tracks.firstIndex { $0.id == last.track.id }
        }
        if index == nil {
            let (liked, likedContext) = try await load(.liked, music: music)
            if let i = liked.firstIndex(where: { $0.id == last.track.id }) {
                tracks = liked
                context = likedContext
                index = i
            }
        }
        guard let start = index, !tracks.isEmpty else {
            try await play(.liked, env: env)
            return
        }
        await music.player.play(tracks, startAt: start, context: context, shuffle: false)
        await settle(music)
        if music.state.status == .error {
            throw NowfrogIntentError(music.state.errorMessage ?? "\(context.title) couldn't start.")
        }
        // where it stopped (not the last seconds: it would end at once)
        let length = Double(last.track.durationSec)
        if last.position > 3, length <= 0 || last.position < length - 5 { await music.seekNow(to: last.position) }
        WidgetPublisher.shared.start(env)
        WidgetPublisher.shared.publish("music button")
        WidgetMusicShelfSource.shared.refreshSoon(env)
    }

    /// Waits for the first sound (or an error), at most `waitForSound`.
    private static func settle(_ music: MusicService) async {
        let deadline = ContinuousClock.now + waitForSound
        while music.state.status == .loading || music.state.status == .idle, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// `nowfrog://open/music/<token>`: Music opens on that page. Never plays: any web page or app can open a
    /// `nowfrog://` link, so only the widgets' App Intents start playback.
    static func navigate(_ token: String, env: AppEnvironment) {
        env.openMusic()
        guard let route = WidgetMusicSource(token: token)?.route else { return }
        Task {
            guard let music = await env.ensureMusic() else { return }
            music.ui.open(route)
        }
    }

    /// Only what is in the library or was played lately (`WidgetMusicShelf.allowsAutoplay`), read again from the
    /// library when the saved shelf doesn't have it (a playlist made a moment ago).
    private static func allowed(_ source: WidgetMusicSource, music: MusicService) async -> Bool {
        if WidgetMusicShelfSource.shared.shelf?.allowsAutoplay(source) == true { return true }
        guard let fresh = try? await WidgetMusicShelfSource.build(music.library) else { return false }
        return fresh.allowsAutoplay(source)
    }

    private static func load(_ source: WidgetMusicSource, music: MusicService) async throws -> ([Track], PlayContext) {
        let library = music.library
        switch source {
        case .liked:
            return (try await library.likedTracks(), PlayContext(type: .liked, title: SFText.t("tabs.liked")))
        case .playlist(let id):
            guard let p = try await library.playlist(id) else { throw NowfrogIntentError("That playlist isn't there any more.") }
            return (try await library.playlistTracks(id), PlayContext(type: .playlist, id: String(id), title: p.name))
        case .mix(let id):
            guard let m = try await library.generatedPlaylist(id) else { throw NowfrogIntentError("That mix isn't ready yet. Open Music once.") }
            return (m.tracks, Home.mixPlayContext(m, SFText.translator))
        case .album(let id):
            let album = try await music.youtube.album(id)
            return (album.tracks, PlayContext(type: .album, id: id, title: album.summary.title))
        case .lastPlaylist:
            let shelf = try? await WidgetMusicShelfSource.build(library)
            let pick = WidgetMusicPicks.quickPlay(.lastPlaylist, shelf: shelf, likedTitle: SFText.t("tabs.liked"))
            guard let resolved = pick.source, resolved != .lastPlaylist else { return try await load(.liked, music: music) }
            return try await load(resolved, music: music)
        }
    }
}
#endif
