import NowfrogCore
import SwiftUI

/// UI state of the Spotifrog world shared by every screen: tab stacks, sheets, toasts, the liked-id set used by the
/// hearts (SF `state/likedIds.ts`) and the library version that screens reload on (SF `libraryEvents`).
@MainActor
@Observable
final class MusicUI {
    let music: MusicService
    let toast = ToastCenter()
    let appearance: MusicAppearance
    /// Transitions and crossfade length (Settings › Playback), handed to the player.
    let playback: MusicPlayback
    /// Aurora colours of the current track (Now Playing backdrop).
    let aurora: AuroraColors
    /// Lyrics loaded this session (Now Playing lyrics view).
    let lyrics: LyricsStore
    /// Download state of tracks and collections (badges, page button, menus, Settings).
    let downloads: DownloadsStore
    /// Home feed, radio, Familiar ↔ Unknown slider, remote images, first launch.
    let discovery: DiscoveryModel
    /// Spotifrog opens on Home.
    var tab = 0
    var paths: [[MusicRoute]] = [[], [], [], []]
    /// Tracks waiting for the Add to playlist sheet.
    var addToPlaylist: [Track]?
    var showSettings = false
    /// The year in review, full screen over the world (SF `/wrapped`; `preview` = Settings › Wrapped preview).
    var wrapped: WrappedLaunch?
    /// Wrapped preview asked from Settings: opened when the Settings sheet has finished closing.
    var wrappedAfterSettings: WrappedLaunch?
    /// Spotifrog profile name and photo (profile circles, Profile page).
    let profile: MusicProfileStore
    /// Milestone celebrations: the tracker and the queue the overlay shows (SF `state/celebrations.ts`).
    let celebrations: CelebrationQueue
    /// Milestone notifications: the Profile permission card and the Settings › Stats switch.
    let milestoneNotifications: MilestoneNotificationsModel
    private(set) var likedIds: Set<String> = []
    /// Tracks in "Suggest less" (the menu item becomes "Suggest more").
    private(set) var dislikedIds: Set<String> = []
    private(set) var version = 0
    @ObservationIgnored private var tapGuard = TapGuard()
    @ObservationIgnored private var watch: Task<Void, Never>?

    init(music: MusicService) {
        self.music = music
        appearance = MusicAppearance(library: music.library, toast: toast)
        playback = MusicPlayback(library: music.library, toast: toast) { [weak music] s in music?.setPlaybackSettings(s) }
        aurora = AuroraColors(library: music.library)
        lyrics = LyricsStore(library: music.library, lrclib: music.lrclib)
        downloads = DownloadsStore(downloader: music.downloader, library: music.library, toast: toast)
        discovery = DiscoveryModel(music: music, toast: toast)
        profile = MusicProfileStore(library: music.library, directory: music.filesDirectory)
        celebrations = CelebrationQueue(library: music.library)
        milestoneNotifications = MilestoneNotificationsModel(library: music.library, toast: toast)
        Task { [downloads] in
            await music.whenDownloadsReady()
            await downloads.loadSnapshot()
        }
        watch = Task { [weak self] in
            guard let stream = await self?.music.library.changes() else { return }
            for await v in stream {
                guard let self else { return }
                self.likedIds = Set((try? await self.music.library.likedIds()) ?? [])
                self.dislikedIds = Set(((try? await self.music.library.dislikes()) ?? []).map(\.trackId))
                self.version = v
            }
        }
    }

    private var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// Opens a page in the current tab; a second open within 500 ms is ignored (SF tap guard).
    func open(_ route: MusicRoute) {
        guard tapGuard.accept(nowMs) else { return }
        paths[tab].append(route)
    }

    var darkChrome: Bool { MusicRoute.darkChrome(path: paths[tab]) }

    // MARK: track actions (each confirms with a toast, as SF TrackMenu)

    func isLiked(_ t: Track) -> Bool { likedIds.contains(t.id) }

    func toggleLike(_ t: Track) {
        let liked = isLiked(t)
        Task {
            do {
                if liked { try await music.library.unlike(t.id) } else { try await music.library.like(t) }
                toast.show(SFText.t(liked ? "menu.like.removed" : "menu.like.added"), symbol: liked ? "heart.slash" : "heart.fill")
            } catch {
                toast.show(SFText.t(liked ? "menu.like.removeFailed" : "menu.like.saveFailed"), symbol: "exclamationmark.triangle")
            }
        }
    }

    func playNext(_ t: Track, context: PlayContext? = nil) { enqueue(t, next: true, context: context) }

    func addToQueue(_ t: Track, context: PlayContext? = nil) { enqueue(t, next: false, context: context) }

    /// Play Next / Add to Queue (SF useTrackActions.enqueue): with an empty queue "next" does not exist, the track
    /// starts at once (as Apple Music), in the list's context (without one, the track alone).
    private func enqueue(_ t: Track, next: Bool, context: PlayContext?) {
        if music.state.queue.current == nil {
            let ctx = context ?? PlayContext(type: .recent, title: t.title)
            Task { await music.player.play([t], startAt: 0, context: ctx, shuffle: false) }
            return
        }
        Task { if next { await music.player.playNext([t]) } else { await music.player.addToQueue([t]) } }
        toast.show(SFText.t(next ? "menu.toast.playNext" : "menu.toast.inQueue", ["title": .string(t.title)]), symbol: "text.badge.checkmark")
    }

    /// Play / Shuffle of a collection read on demand (SF `playLoaded`): empty → "nothing to play", failure → toast.
    func playLoaded(_ context: PlayContext, shuffle: Bool, _ load: @escaping @Sendable () async throws -> [Track]) {
        Task {
            do {
                let tracks = try await load()
                guard !tracks.isEmpty else {
                    toast.show(SFText.t("menu.emptyCollection", ["title": .string(context.title)]), symbol: "music.note.list")
                    return
                }
                await music.player.play(tracks, startAt: shuffle ? Int.random(in: 0..<tracks.count) : 0, context: context, shuffle: shuffle)
            } catch {
                toast.show(SFText.t("toast.play.failed", ["what": .string(context.title)]), symbol: "exclamationmark.triangle")
            }
        }
    }

    /// Play Next / Add to Queue of a whole collection, in order (SF `enqueueLoaded`); with an empty queue the collection
    /// starts at once.
    func enqueueLoaded(_ context: PlayContext, next: Bool, _ load: @escaping @Sendable () async throws -> [Track]) {
        Task {
            do {
                let tracks = try await load()
                guard !tracks.isEmpty else {
                    toast.show(SFText.t("menu.emptyCollection", ["title": .string(context.title)]), symbol: "music.note.list")
                    return
                }
                if music.state.queue.current == nil {
                    await music.player.play(tracks, startAt: 0, context: context, shuffle: false)
                    return
                }
                if next { await music.player.playNext(tracks) } else { await music.player.addToQueue(tracks) }
                toast.show(SFText.t(next ? "menu.toast.playNext" : "menu.toast.inQueue", ["title": .string(context.title)]), symbol: "text.badge.checkmark")
            } catch {
                toast.show(SFText.t("menu.addFailed", ["title": .string(context.title)]), symbol: "exclamationmark.triangle")
            }
        }
    }

    /// "Start Radio" from the track (SF startRadio kind track).
    func startRadio(_ t: Track) { discovery.startRadio(.track(t)) }

    func isDisliked(_ t: Track) -> Bool { dislikedIds.contains(t.id) }

    /// "Suggest Less Like This" (SF suggestLess): saved among the dislikes; if the track is playing in a radio or in
    /// autoplay, playback moves to the next one.
    func suggestLess(_ t: Track) {
        Task {
            do { try await music.library.dislike(t) } catch {
                toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle")
                return
            }
            toast.show(SFText.t("toast.suggest.less"), symbol: "hand.thumbsdown")
            let queue = music.state.queue
            let type = queue.playContext?.type
            if queue.current?.id == t.id && (type == .radio || type == .autoplay) { await music.player.next() }
        }
    }

    /// "Suggest More Like This": undoes Suggest Less.
    func suggestMore(_ t: Track) {
        Task {
            do { try await music.library.undislike(t.id) } catch {
                toast.show(SFText.t("toast.saveFailed"), symbol: "exclamationmark.triangle")
                return
            }
            toast.show(SFText.t("toast.suggest.more"), symbol: "hand.thumbsup")
        }
    }

    func playAll(_ tracks: [Track], from index: Int = 0, context: PlayContext, shuffle: Bool = false) {
        guard !tracks.isEmpty else {
            toast.show(SFText.t("menu.emptyCollection", ["title": .string(context.title)]), symbol: "exclamationmark.triangle")
            return
        }
        Task { await music.player.play(tracks, startAt: shuffle ? Int.random(in: 0..<tracks.count) : index, context: context, shuffle: shuffle) }
    }

    func goToArtist(_ t: Track) {
        guard let id = t.artistId else { return }
        open(.artist(id: id, seed: ArtistSummary(id: id, name: t.artists.first ?? "")))
    }

    func goToAlbum(_ t: Track) {
        guard let id = t.albumId else { return }
        open(.album(id: id, seed: AlbumSummary(id: id, title: t.album ?? "", artists: t.artists, artistId: t.artistId, artworkUrl: t.artworkUrl)))
    }
}

/// Track menu (SF `TrackMenu.tsx`), fixed order: downloads, Like/Unlike, Add to playlist · Play next, Add to queue,
/// Start radio · Go to artist, Go to album · Suggest less/more · page extras.
struct TrackMenuItems: View {
    let track: Track
    let ui: MusicUI
    var extras: AnyView?
    /// The list's context: Play Next with an empty queue starts the track in it.
    var context: PlayContext?
    /// Runs page openings (Now Playing closes first, SF useTrackMenuItems).
    var openPage: ((@escaping () -> Void) -> Void)?
    /// Replaces the shared Add to playlist sheet (Now Playing presents its own).
    var addToPlaylist: (() -> Void)?

    var body: some View {
        Section {
            // download items first, as in the Menu.dc.html mockup
            TrackDownloadMenuItems(track: track, store: ui.downloads)
            let liked = ui.isLiked(track)
            Button { ui.toggleLike(track) } label: {
                Label(SFText.t(liked ? "common.unlike" : "common.like"), systemImage: liked ? "heart.slash" : "heart")
            }
            Button { if let addToPlaylist { addToPlaylist() } else { ui.addToPlaylist = [track] } } label: { Label(SFText.t("nav.addToPlaylist"), systemImage: "text.badge.plus") }
        }
        Section {
            Button { ui.playNext(track, context: context) } label: { Label(SFText.t("common.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button { ui.addToQueue(track, context: context) } label: { Label(SFText.t("common.addToQueue"), systemImage: "text.line.last.and.arrowtriangle.forward") }
            Button { ui.startRadio(track) } label: { Label(SFText.t("menu.startRadio"), systemImage: "dot.radiowaves.left.and.right") }
        }
        if track.artistId != nil || track.albumId != nil {
            Section {
                if track.artistId != nil {
                    Button { go { ui.goToArtist(track) } } label: { Label(SFText.t("menu.goArtist"), systemImage: "music.microphone") }
                }
                if track.albumId != nil {
                    Button { go { ui.goToAlbum(track) } } label: { Label(SFText.t("menu.goAlbum"), systemImage: "square.stack") }
                }
            }
        }
        Section {
            if ui.isDisliked(track) {
                Button { ui.suggestMore(track) } label: { Label(SFText.t("menu.suggestMore"), systemImage: "hand.thumbsup") }
            } else {
                Button { ui.suggestLess(track) } label: { Label(SFText.t("menu.suggestLess"), systemImage: "hand.thumbsdown") }
            }
        }
        if let extras { Section { extras } }
    }

    private func go(_ action: @escaping () -> Void) {
        if let openPage { openPage(action) } else { action() }
    }
}

/// Swipe actions (SF `SwipeActions.tsx` colours): leading Play Next (accent) and Add to Queue (#FF9500); trailing
/// Like (#FF2D55) / Unlike (#FF3B30), or a custom action such as Remove.
struct TrackSwipes: ViewModifier {
    let track: Track
    let ui: MusicUI
    var trailing: (label: String, symbol: String, run: () -> Void)?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { ui.playNext(track) } label: { Label(SFText.t("common.playNext"), systemImage: "text.line.first.and.arrowtriangle.forward") }
                    .tint(SFTheme.accent(scheme))
                Button { ui.addToQueue(track) } label: { Label(SFText.t("common.addToQueue"), systemImage: "text.line.last.and.arrowtriangle.forward") }
                    .tint(Color(hex: 0xFF9500))
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if let trailing {
                    Button(role: .destructive, action: trailing.run) { Label(trailing.label, systemImage: trailing.symbol) }
                        .tint(Color(hex: 0xFF3B30))
                } else {
                    let liked = ui.isLiked(track)
                    Button { ui.toggleLike(track) } label: {
                        Label(SFText.t(liked ? "common.unlike" : "common.like"), systemImage: liked ? "heart.slash.fill" : "heart.fill")
                    }
                    .tint(liked ? Color(hex: 0xFF3B30) : Color(hex: 0xFF2D55))
                }
            }
    }
}

extension View {
    func trackSwipes(_ track: Track, _ ui: MusicUI, trailing: (label: String, symbol: String, run: () -> Void)? = nil) -> some View {
        modifier(TrackSwipes(track: track, ui: ui, trailing: trailing))
    }
}

/// A 40 pt glass circle with a symbol (Library title buttons, SF `GlassCircleButton`).
struct GlassCircleButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(SFTheme.text(scheme))
                .frame(width: 40, height: 40).contentShape(Circle())
        }
        .buttonStyle(PressOpacityStyle())
        .musicGlass(in: Circle())
        .accessibilityLabel(label)
    }
}

/// One opening of the year in review (SF `/wrapped`, `/wrapped?preview=1`).
struct WrappedLaunch: Identifiable {
    let id = UUID()
    let preview: Bool
}
