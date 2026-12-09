import NowfrogCore
import SwiftUI
import UIKit

/// Loading state of the recap's data (one read).
enum RecapLoad {
    case loading
    case ready(WrappedData)
    case error
}

/// State and logic of one Wrapped opening (SF `app/wrapped.tsx`, WrappedContent):
/// - Opening: `previews.begin` holds the player's queue (the cards' music starts only after it, or after 1.5 s if the
///   hold does not answer); the intro shows at once (the year is known), the other cards and the bars when the data
///   arrives (`Wrapped.loadWrapped`, one read).
/// - Stories (`Stories`): a tick every 100 ms only with the app active, not paused, without VoiceOver and before the
///   end; taps on the left third go back, elsewhere forward, a long press pauses. With VoiceOver the story does not
///   advance by itself: the adjustable action moves it, announcing the new card.
/// - Background or a system interruption (call): pause and stop the preview; it stays paused (with the badge) until a
///   tap, and no preview starts during the interruption.
/// - Final card: «Create Top <year> Playlist» once per year (the id is remembered in app_state unless it is a preview
///   outside the year's window), then «Open Playlist»; «Share» renders the share card.
@MainActor
@Observable
final class RecapSession {
    /// A tick never advances more than this (a stalled main thread does not skip a card).
    static let maxTickMs = 1000.0
    static let tick: Duration = .milliseconds(100)
    /// If the queue hold does not answer, the cards' music starts anyway after this time.
    static let beginTimeout: Duration = .milliseconds(1500)

    let preview: Bool
    /// Year of the recap; nil outside the window without preview (the screen closes at once).
    let year: Int?
    /// Seed of the quiz: one per opening (stable order of the answers).
    let seed: UInt32
    private(set) var load: RecapLoad = .loading
    private(set) var cards: [WrappedCardKind] = []
    private(set) var story = Stories.initialStory()
    /// The queue hold answered (or timed out): the cards' music may start.
    private(set) var begun = false
    /// Paused by the background or an interruption: resumes only with a tap.
    private(set) var suspended = false
    /// Closing started (X or «Open Playlist»): no ticks and no previews, which would hold the queue again.
    private(set) var closing = false
    private(set) var playlist: RecapPlaylist = .idle
    private(set) var appActive = true
    private(set) var screenReader = false

    @ObservationIgnored private let ui: MusicUI
    @ObservationIgnored private var madePreviews: WrappedPreviews?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var press: (at: ContinuousClock.Instant, left: Bool)?
    /// One playlist creation at a time, also with two taps in the same frame.
    @ObservationIgnored private var playlistLock = false
    /// One share at a time.
    @ObservationIgnored private var shareLock = false
    @ObservationIgnored private var shareArtist: UIImage?
    @ObservationIgnored private var shareTrack: UIImage?
    /// Share-card images still loading (waited for, at most `RecapShare.imagesMaxWait`, before rendering).
    @ObservationIgnored private var shareImagesPending = 0

    init(ui: MusicUI, preview: Bool, now: Date = Date()) {
        self.ui = ui
        self.preview = preview
        year = Wrapped.wrappedYearFor(now, preview: preview)
        seed = UInt32(truncatingIfNeeded: Int64(now.timeIntervalSince1970 * 1000))
    }

    /// The cards' music (created on first use: a discarded session never builds a player).
    var previews: WrappedPreviews {
        if let p = madePreviews { return p }
        let p = WrappedPreviews(music: ui.music)
        madePreviews = p
        return p
    }

    // MARK: derived

    var data: WrappedData? {
        if case .ready(let d) = load { return d }
        return nil
    }

    var failed: Bool {
        if case .error = load { return true }
        return false
    }

    /// The year has no minutes: the empty message.
    var empty: Bool { data != nil && cards.isEmpty }
    var showStory: Bool { !cards.isEmpty }
    var index: Int { min(story.index, max(0, cards.count - 1)) }
    var kind: WrappedCardKind { index < cards.count ? cards[index] : .intro }
    var progress: Double { Stories.progressOf(story, kind) }

    /// Track playing under the current card (nil: silent card).
    var musicTrack: Track? {
        guard let data, !cards.isEmpty else { return nil }
        return Wrapped.cardTrack(kind, data, answered: story.answered)
    }

    /// Music allowed: queue held, not closing, not paused by the background or an interruption, data to show.
    var musicActive: Bool { begun && !closing && !suspended && !empty }

    private var ticking: Bool {
        !closing && appActive && !suspended && !story.paused && !screenReader && !cards.isEmpty
            && !Stories.isFinished(story, cards: cards)
    }

    // MARK: lifecycle

    /// Starts the opening once: closes at once without a year, otherwise holds the queue, reads the data and the
    /// playlist already created.
    func start() {
        guard !started else { return }
        started = true
        guard let year else {
            leave()
            return
        }
        let previews = self.previews
        previews.onInterruption = { [weak self] began in
            if began { self?.suspend() }
        }
        Task { [weak self] in
            await previews.begin()
            self?.begun = true
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.beginTimeout)
            self?.begun = true
        }
        let stats = ui.music.library.stats
        Task { [weak self] in
            do {
                let d = try await Wrapped.loadWrapped(stats, year: year, now: Date())
                self?.ready(d)
            } catch {
                self?.load = .error
            }
        }
        // «Top <year>» already created at an earlier opening (and still in the Library): «Open Playlist» at once. The
        // preview outside the year's window neither reads nor saves it.
        let library = ui.music.library
        let options = WrappedPlaylistOptions(preview: preview)
        Task { [weak self] in
            let saved = try? await library.savedWrappedPlaylist(year: year, options: options)
            guard let self, let id = saved ?? nil, self.playlist == .idle else { return }
            self.playlist = .done(id)
        }
    }

    /// The screen went away: no more ticks (the previews end through `wrappedMusic`).
    func stop() {
        closing = true
        updateTicking()
    }

    private func ready(_ d: WrappedData) {
        load = .ready(d)
        cards = Wrapped.wrappedCards(d)
        updateTicking()
        preloadShareImages(d)
    }

    func setScene(_ phase: ScenePhase) {
        appActive = phase == .active
        if phase == .background {
            if let p = madePreviews { Task { await p.stop() } }
            suspend()
        }
        updateTicking()
    }

    func setScreenReader(_ on: Bool) {
        screenReader = on
        updateTicking()
    }

    /// Pause from the background or an interruption: the story stops until a tap.
    private func suspend() {
        suspended = true
        dispatch(.pause)
    }

    func leave() {
        closing = true
        updateTicking()
        if let p = madePreviews { Task { await p.end() } }
        ui.wrapped = nil
    }

    // MARK: story

    private func dispatch(_ action: StoryAction) {
        story = Stories.storyReducer(story, action, cards: cards)
        updateTicking()
    }

    private func updateTicking() {
        if !ticking {
            tickTask?.cancel()
            tickTask = nil
            return
        }
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            var last = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                guard !Task.isCancelled, let self else { return }
                let now = ContinuousClock.now
                let dt = min(Self.maxTickMs, Self.milliseconds(now - last))
                last = now
                self.dispatch(.tick(dt: dt))
            }
        }
    }

    private static func milliseconds(_ d: Duration) -> Double {
        let c = d.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }

    /// Finger down on the tap layer: pauses while held.
    func pressBegan(left: Bool) {
        press = (ContinuousClock.now, left)
        if !suspended { dispatch(.press) }
    }

    /// Finger up: a short tap moves (left third back, elsewhere forward), a long press only resumes. After the
    /// background or an interruption the first tap only resumes.
    func pressEnded() {
        guard let p = press else { return }
        press = nil
        if suspended {
            suspended = false
            dispatch(.resume)
            return
        }
        let held = Self.milliseconds(ContinuousClock.now - p.at)
        dispatch(.release(heldMs: held, side: p.left ? .left : .right))
    }

    /// VoiceOver adjustable action: moves one card and announces it with its title.
    func step(_ side: StorySide) {
        let action = StoryAction.release(heldMs: 0, side: side)
        let next = Stories.storyReducer(story, action, cards: cards)
        suspended = false
        dispatch(action)
        AccessibilityNotification.Announcement(storyText(next.index)).post()
    }

    /// Position and title of card `i` (VoiceOver).
    func storyText(_ i: Int) -> String {
        guard let year, i >= 0, i < cards.count else { return "" }
        let title = RecapText.cardTitle(cards[i], year: year)
        return SFText.t("wrapped.a11y.story", ["current": .number(Double(i + 1)), "total": .number(Double(cards.count)),
                                               "title": .string(title)])
    }

    /// Answering counts as a tap: it removes the pause (also the background's), so the solution runs and the story
    /// then moves on.
    func answer() {
        suspended = false
        dispatch(.resume)
        dispatch(.answer)
    }

    // MARK: final card

    func onPlaylist() {
        guard let data else { return }
        if case .done(let id) = playlist {
            openPlaylist(id)
            return
        }
        guard !playlistLock else { return }
        playlistLock = true
        playlist = .busy
        let name = Wrapped.wrappedPlaylistName(data.year, translator: SFText.translator)
        let library = ui.music.library
        let options = WrappedPlaylistOptions(preview: preview)
        let translator = SFText.translator
        let toast = ui.toast
        // createWrappedPlaylist saves the id and makes no duplicates (also after a failed add); the preview outside the
        // window saves nothing: December's real playlist stays free. The Library refreshes by itself (bump).
        Task { [weak self] in
            do {
                let id = try await library.createWrappedPlaylist(data, options: options, translator: translator)
                // stays locked: the year's playlist exists, the button now opens it
                self?.playlist = .done(id)
                toast.show(SFText.t("wrapped.playlist.created", ["name": .string(name)]))
            } catch {
                self?.playlistLock = false
                self?.playlist = .idle
                toast.show(SFText.t("wrapped.playlist.failed"), symbol: "exclamationmark.triangle")
            }
        }
    }

    /// The playlist opens in the tab under the cover, after closing it.
    private func openPlaylist(_ id: Int64) {
        closing = true
        updateTicking()
        if let p = madePreviews { Task { await p.end() } }
        ui.wrapped = nil
        ui.open(.playlist(id: id))
    }

    private func preloadShareImages(_ d: WrappedData) {
        let artistURL = d.artists.first?.artist.artworkUrl
        let trackURL = d.tracks.first?.track.artworkUrl
        shareImagesPending = (artistURL == nil ? 0 : 1) + (trackURL == nil ? 0 : 1)
        if let artistURL {
            Task { [weak self] in
                let image = await RecapShare.loadImage(artistURL)
                self?.shareArtist = image
                self?.shareImagesPending -= 1
            }
        }
        if let trackURL {
            Task { [weak self] in
                let image = await RecapShare.loadImage(trackURL)
                self?.shareTrack = image
                self?.shareImagesPending -= 1
            }
        }
    }

    /// 9:16 image of the share card with the share text (text only if rendering fails).
    func share() {
        guard let data, !shareLock else { return }
        shareLock = true
        Task { [weak self] in
            let deadline = ContinuousClock.now + RecapShare.imagesMaxWait
            while ContinuousClock.now < deadline {
                guard let pending = self?.shareImagesPending, pending > 0 else { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self else { return }
            let text = Wrapped.wrappedShareText(data, translator: SFText.translator)
            let image = RecapShare.render(data, artist: self.shareArtist, track: self.shareTrack)
            RecapShare.present(image: image, text: text)
            self.shareLock = false
        }
    }
}
