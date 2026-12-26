import AppIntents
import SwiftUI
import WidgetKit
import NowfrogCore

// The music widgets' views (`MusicWidgets.swift`): every colour, font and background from the widget's theme
// (`NewShell`, `NewLook`). Names wrap over two lines and shrink a little rather than end in "…" (`MusicName`).

struct MusicWidgetView: View {
    let kind: MusicKind
    let entry: MusicEntry
    @Environment(\.shownFamily) private var family

    var body: some View {
        if family.isMusicAccessory {
            MusicLockView(kind: kind, entry: entry)
        } else {
            NewShell(theme: entry.theme, hero: hero, date: entry.date) {
                if !entry.hasData {
                    NewOpenApp(symbol: kind.symbol)
                } else {
                    content
                }
            }
        }
    }

    /// Quick Play's cover behind the Classic and Poster backgrounds.
    private var hero: WidgetItem? {
        guard kind == .quickPlay, entry.hasData else { return nil }
        let c = entry.quickPick
        return c.image.map { WidgetItem(id: c.id, kind: .playlist, title: c.title, subtitle: c.subtitle, image: $0, link: c.link) }
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case .quickPlay: QuickPlayView(entry: entry)
        case .playlists: MusicGridView(kicker: "Playlists", symbol: kind.symbol, empty: "No playlists yet.", entry: entry,
                                       items: playlists, rows: family == .systemMedium ? 1 : 2)
        case .jumpBackIn: MusicGridView(kicker: "Jump back in", symbol: kind.symbol, empty: "Nothing played lately.", entry: entry,
                                        items: entry.shelf.map { WidgetMusicPicks.jumpBackIn($0, limit: 4) } ?? [], rows: 1)
        case .mixes: MixesView(entry: entry)
        case .stats: ListeningView(entry: entry)
        case .lockMusic: EmptyView()
        }
    }

    private var playlists: [WidgetMusicCollection] {
        guard let shelf = entry.shelf else { return [] }
        return WidgetMusicPicks.playlists(shelf, chosen: entry.chosen, order: entry.order, limit: family == .systemMedium ? 4 : 8)
    }
}

// MARK: - Pieces

/// A name over `lines` lines at the first of `sizes` at which its longest word fits whole, shrinking a little more
/// before it would end in "…".
struct MusicName: View {
    let text: String
    var lines = 2
    let sizes: [CGFloat]
    let font: (CGFloat) -> Font
    /// How far a long name may shrink to stay within `lines` (a name is never cut with "…" while it can still shrink).
    var shrink: CGFloat = 0.5

    var body: some View {
        // a letter-spaced name ("R O C K S T A R") is one word: one line, shrunk to fit, never broken between letters
        let spaced = WidgetLabels.isLetterSpaced(text)
        let word = WidgetLabels.longestWord(text)
        ViewThatFits(in: .horizontal) {
            ForEach(Array(sizes.enumerated()), id: \.offset) { pair in
                ZStack(alignment: .topLeading) {
                    Text(word).font(font(pair.element)).lineLimit(1).fixedSize().hidden()
                    Text(text)
                        .font(font(pair.element))
                        .lineLimit(spaced ? 1 : lines)
                        .minimumScaleFactor(spaced ? min(shrink, 0.4) : shrink)
                        .multilineTextAlignment(.leading)
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
    }
}

/// Starts the collection: in the app without opening it (an audio playback intent), or, for an album, by opening
/// nowfrog and playing it there (an App Intent too: no `nowfrog://` link ever starts playback).
struct MusicPlayTap<Content: View>: View {
    let collection: WidgetMusicCollection
    @ViewBuilder let content: Content

    var body: some View {
        if let source = collection.source {
            if source.playsWithoutOpening {
                Button(intent: PlayMusicSourceIntent(source)) { content }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(collection.title)")
            } else {
                Button(intent: OpenAndPlayMusicIntent(source)) { content }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(collection.title) in nowfrog")
            }
        } else {
            WidgetLink(link: collection.link) { content }
        }
    }
}

/// A round play button in the look's accent (the glyph cut out of it in the tinted modes).
struct MusicPlayBadge: View {
    var size: CGFloat = 22
    var symbol = "play.fill"
    var onPicture = false
    @Environment(\.newLook) private var look

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(onPicture ? Color.black : look.onAccent)
            .knockout(look.theme)
            .frame(width: size, height: size)
            .background(onPicture ? (look.isCyber ? Neon.cyan : Color.white) : look.accent, in: Circle())
            .compositingGroup()
            .newGlow(look.accent, look, radius: 4)
            .widgetAccentable()
    }
}

extension WidgetMusicCollection.Kind {
    var symbol: String {
        switch self {
        case .liked: return "heart.fill"
        case .playlist: return "music.note.list"
        case .album: return "square.stack"
        case .mix: return "sparkles"
        }
    }

    var label: String {
        switch self {
        case .liked: return "Liked"
        case .playlist: return "Playlist"
        case .album: return "Album"
        case .mix: return "Mix"
        }
    }
}

// MARK: - Quick Play

/// One tap plays: the source's cover, its name and a big play button; the whole widget is the button.
struct QuickPlayView: View {
    let entry: MusicEntry
    @Environment(\.newLook) private var look

    var body: some View {
        let c = entry.quickPick
        MusicPlayTap(collection: c) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    NewCover(image: c.image, title: c.title, symbol: c.kind.symbol, showsTitle: false)
                        .frame(width: 58, height: 58)
                    Spacer(minLength: 0)
                    MusicPlayBadge(size: 44, symbol: c.kind == .liked ? "shuffle" : "play.fill")
                }
                Spacer(minLength: 0)
                NewKicker(text: c.kind == .liked ? "Shuffle" : "Quick play", symbol: "play.circle")
                MusicName(text: look.headline(c.title), lines: 2, sizes: [17, 15, 13], font: look.heading)
                    .foregroundStyle(look.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect)
        }
    }
}

// MARK: - Playlists and Jump back in

/// Covers in rows of four, a name (two lines) under each; a tap plays it.
struct MusicGridView: View {
    let kicker: String
    let symbol: String
    let empty: String
    let entry: MusicEntry
    let items: [WidgetMusicCollection]
    let rows: Int
    var showsKind = false
    @Environment(\.newLook) private var look

    private let columns = 4
    private let gap: CGFloat = 10

    var body: some View {
        if items.isEmpty {
            NewEmpty(title: kicker, symbol: symbol, text: entry.shelf == nil ? "Open Music once to fill this in." : empty)
                .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                NewKicker(text: kicker, symbol: symbol)
                GeometryReader { geo in
                    let side = coverSide(geo.size)
                    VStack(alignment: .leading, spacing: rows > 1 ? 10 : 0) {
                        ForEach(0..<rows, id: \.self) { r in
                            HStack(alignment: .top, spacing: gap) {
                                ForEach(Array(items.dropFirst(r * columns).prefix(columns))) { c in
                                    tile(c, side: side)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
        }
    }

    /// As wide as a column allows, short enough to leave two lines of name (and the meta line on large) under it.
    private func coverSide(_ size: CGSize) -> CGFloat {
        let byWidth = (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let text: CGFloat = rows > 1 ? 44 : 30
        let byHeight = (size.height - CGFloat(rows - 1) * 10) / CGFloat(rows) - text
        return max(30, min(byWidth, byHeight))
    }

    private func tile(_ c: WidgetMusicCollection, side: CGFloat) -> some View {
        MusicPlayTap(collection: c) {
            VStack(alignment: .leading, spacing: 4) {
                NewCover(image: c.image, title: c.title, symbol: c.kind.symbol, corner: look.smallCorner, showsTitle: false)
                    .frame(width: side, height: side)
                    .overlay(alignment: .bottomTrailing) {
                        MusicPlayBadge(size: min(24, side * 0.34), symbol: c.source?.playsWithoutOpening == false ? "arrow.up.forward" : "play.fill",
                                       onPicture: true)
                            .padding(4)
                    }
                MusicName(text: c.title, lines: 2, sizes: [11.5, 10.5, 9.5, 8.5], font: look.title)
                    .foregroundStyle(look.primary)
                if rows > 1 {
                    Text(showsKind ? c.kind.label : c.subtitle)
                        .font(look.body(9.5))
                        .foregroundStyle(look.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(width: side, alignment: .leading)
        }
    }
}

// MARK: - Your Mixes

/// The Weekly Discoveries and the Daily Mixes as cards with their name on the cover and a play button.
struct MixesView: View {
    let entry: MusicEntry
    @Environment(\.newLook) private var look

    var body: some View {
        let mixes = Array((entry.shelf?.mixes ?? []).prefix(3))
        if mixes.isEmpty {
            NewEmpty(title: "Your mixes", symbol: "sparkles",
                     text: entry.shelf == nil ? "Open Music once to fill this in." : "Your mixes appear after a few days of listening.")
                .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                NewKicker(text: "Your mixes", symbol: "sparkles")
                HStack(spacing: 8) {
                    ForEach(mixes) { card($0) }
                    ForEach(0..<(3 - mixes.count), id: \.self) { _ in Color.clear }
                }
            }
        }
    }

    private func card(_ m: WidgetMusicCollection) -> some View {
        MusicPlayTap(collection: m) {
            ZStack(alignment: .bottomLeading) {
                NewCover(image: m.image, title: m.title, symbol: "sparkles", corner: look.smallCorner, showsTitle: false)
                if look.fullColor {
                    LinearGradient(colors: [.clear, look.shade.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                        .clipShape(.rect(cornerRadius: look.smallCorner, style: .continuous))
                }
                HStack(alignment: .bottom, spacing: 4) {
                    MusicName(text: look.headline(m.title), lines: 2, sizes: [12.5, 11.5, 10.5], font: look.heading)
                        .foregroundStyle(look.onPicture)
                    MusicPlayBadge(size: 22, onPicture: true)
                }
                .padding(6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.colorScheme, .dark)
        }
    }
}

// MARK: - Listening

/// Minutes today (big), this week and the week's top artist, as Spotifrog's stats count them.
struct ListeningView: View {
    let entry: MusicEntry
    @Environment(\.newLook) private var look

    var body: some View {
        let cal = Calendar.autoupdatingCurrent
        if let stats = entry.shelf?.stats {
            let today = stats.today(at: entry.date, calendar: cal)
            let week = stats.week(at: entry.date, calendar: cal)
            VStack(alignment: .leading, spacing: 2) {
                NewKicker(text: "Listening", symbol: "headphones")
                Spacer(minLength: 0)
                OneOf([WidgetMusicText.minutes(today), WidgetMusicText.compactMinutes(today)]) {
                    Text($0).font(look.number(26)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .foregroundStyle(look.accent)
                .newGlow(look.accent, look, radius: 4)
                .widgetAccentable()
                Text("today")
                    .font(look.body(11))
                    .foregroundStyle(look.secondary)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text("This week").font(look.body(11)).foregroundStyle(look.secondary).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(WidgetMusicText.compactMinutes(week))
                        .font(look.body(11).monospacedDigit())
                        .foregroundStyle(look.primary)
                        .fixedSize()
                }
                if let top = stats.topArtist(at: entry.date, calendar: cal) {
                    MusicName(text: "Top: " + top, lines: 2, sizes: [12, 11], font: look.title)
                        .foregroundStyle(look.primary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        } else {
            NewEmpty(title: "Listening", symbol: "headphones", text: "Open Music once to fill this in.")
                .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        }
    }
}

// MARK: - Now Playing, large

/// The "Now Playing" widget's large size: big artwork, the track, its progress (running by itself while playing)
/// and Shuffle, Previous, Play/Pause and Next. Full bleed (the system margins are off): text inset by `widgetInsets`.
struct NowPlayingLargeView: View {
    let entry: NewEntry
    @Environment(\.newLook) private var look
    @Environment(\.widgetInsets) private var pad

    var body: some View {
        if let np = entry.sidecar.nowPlaying {
            ZStack {
                NewCover(image: np.image, title: np.title, symbol: "music.note", corner: 0, showsTitle: false)
                    .blur(radius: look.fullColor ? 28 : 0)
                if look.fullColor { Color.black.opacity(0.45) }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 14) {
                        NewCover(image: np.image, title: np.title, symbol: "music.note", corner: look.corner, showsTitle: false)
                            .frame(width: 136, height: 136)
                            .shadow(color: .black.opacity(look.fullColor ? 0.35 : 0), radius: 8, y: 4)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(look.kicker(np.isPlaying ? "Now playing" : "Paused"))
                                .font(look.caps(10))
                                .tracking(look.tracking)
                                .foregroundStyle(look.isCyber ? Neon.magenta : look.onPictureSecondary)
                                .lineLimit(1)
                            MusicName(text: look.headline(np.title), lines: 3, sizes: [21, 19, 17, 15], font: look.heading)
                                .foregroundStyle(look.onPicture)
                                .layoutPriority(1)
                            MusicName(text: np.artist, lines: 2, sizes: [12, 11], font: look.body, shrink: 0.8)
                                .foregroundStyle(look.onPictureSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                    progress(np)
                    controls(np)
                }
                .padding(pad)
            }
            .environment(\.colorScheme, .dark)
            .widgetURL(URL(string: np.link))
        } else if let last = entry.sidecar.lastPlayed {
            lastPlayed(last)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                NewEmpty(title: "Now playing", symbol: "music.note", text: "Nothing played yet.")
                Button(intent: PlayMusicSourceIntent(.liked)) {
                    HStack(spacing: 8) {
                        MusicPlayBadge(size: 40, symbol: "shuffle")
                        Text("Shuffle Liked Songs").font(look.title(14)).foregroundStyle(look.primary)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(pad)
            .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        }
    }

    /// The player is empty (nowfrog restarted): the track played last, where it stopped, and Play resumes it without
    /// opening nowfrog (`ResumeLastPlayedIntent`).
    private func lastPlayed(_ last: WidgetLastPlayed) -> some View {
        ZStack {
            NewCover(image: last.image, title: last.title, symbol: "music.note", corner: 0, showsTitle: false)
                .blur(radius: look.fullColor ? 28 : 0)
            if look.fullColor { Color.black.opacity(0.45) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    NewCover(image: last.image, title: last.title, symbol: "music.note", corner: look.corner, showsTitle: false)
                        .frame(width: 136, height: 136)
                        .shadow(color: .black.opacity(look.fullColor ? 0.35 : 0), radius: 8, y: 4)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(look.kicker("Last played"))
                            .font(look.caps(10))
                            .tracking(look.tracking)
                            .foregroundStyle(look.isCyber ? Neon.magenta : look.onPictureSecondary)
                            .lineLimit(1)
                        MusicName(text: look.headline(last.title), lines: 3, sizes: [21, 19, 17, 15], font: look.heading)
                            .foregroundStyle(look.onPicture)
                            .layoutPriority(1)
                        MusicName(text: last.artist, lines: 2, sizes: [12, 11], font: look.body, shrink: 0.8)
                            .foregroundStyle(look.onPictureSecondary)
                    }
                }
                Spacer(minLength: 0)
                if let d = last.duration, d > 0 {
                    VStack(spacing: 3) {
                        ProgressView(value: WidgetMusicText.fraction(elapsed: last.position, duration: d))
                            .progressViewStyle(.linear)
                            .tint(barTint)
                            .widgetAccentable()
                        HStack {
                            Text(WidgetMusicText.clock(last.position))
                            Spacer(minLength: 4)
                            Text(WidgetMusicText.clock(d))
                        }
                        .font(look.body(10).monospacedDigit())
                        .foregroundStyle(look.onPictureSecondary)
                    }
                }
                HStack {
                    Spacer(minLength: 0)
                    Button(intent: ResumeLastPlayedIntent()) {
                        MusicPlayBadge(size: 54, symbol: "play.fill", onPicture: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Resume")
                    Spacer(minLength: 0)
                }
            }
            .padding(pad)
        }
        .environment(\.colorScheme, .dark)
        .widgetURL(URL(string: last.link))
    }

    private var barTint: Color { look.isCyber ? Neon.cyan : .white }

    @ViewBuilder private func progress(_ np: WidgetNowPlaying) -> some View {
        if let interval = np.playingInterval {
            VStack(spacing: 3) {
                ProgressView(timerInterval: interval, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear)
                    .tint(barTint)
                    .widgetAccentable()
                HStack {
                    Text(timerInterval: interval, countsDown: false)
                    Spacer(minLength: 4)
                    Text(WidgetMusicText.clock(np.duration ?? 0))
                }
                .font(look.body(10).monospacedDigit())
                .foregroundStyle(look.onPictureSecondary)
            }
        } else if let d = np.duration, d > 0 {
            VStack(spacing: 3) {
                ProgressView(value: WidgetMusicText.fraction(elapsed: np.elapsed, duration: d))
                    .progressViewStyle(.linear)
                    .tint(barTint)
                    .widgetAccentable()
                HStack {
                    Text(WidgetMusicText.clock(np.elapsed ?? 0))
                    Spacer(minLength: 4)
                    Text(WidgetMusicText.clock(d))
                }
                .font(look.body(10).monospacedDigit())
                .foregroundStyle(look.onPictureSecondary)
            }
        }
    }

    private func controls(_ np: WidgetNowPlaying) -> some View {
        HStack {
            control(.shuffle, "shuffle", on: np.shuffle == true)
            Spacer(minLength: 0)
            control(.previous, "backward.fill")
            Spacer(minLength: 0)
            Button(intent: ToggleMusicPlaybackIntent()) {
                MusicPlayBadge(size: 54, symbol: np.isPlaying ? "pause.fill" : "play.fill", onPicture: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(np.isPlaying ? "Pause" : "Play")
            Spacer(minLength: 0)
            control(.next, "forward.fill")
            Spacer(minLength: 0)
            // balances Shuffle, so Play/Pause sits in the middle
            Color.clear.frame(width: 36, height: 36)
        }
    }

    private func control(_ action: MusicTransportIntent.Action, _ symbol: String, on: Bool = false) -> some View {
        Button(intent: MusicTransportIntent(action)) {
            Image(systemName: symbol)
                .font(.system(size: action == .shuffle ? 16 : 22, weight: .semibold))
                .foregroundStyle(action == .shuffle ? (on ? barTint : look.onPictureSecondary.opacity(0.7)) : look.onPicture)
                .frame(width: 36, height: 36)
                .contentShape(.rect)
                .widgetAccentable(action != .shuffle || on)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action == .shuffle ? (on ? "Shuffle off" : "Shuffle on") : (action == .next ? "Next" : "Previous"))
    }
}

// MARK: - Lock Screen

/// Play/Pause (circular), "♪ title — artist" (inline) and Quick Play (rectangular). The system tints them; the theme
/// brings its type.
struct MusicLockView: View {
    let kind: MusicKind
    let entry: MusicEntry
    @Environment(\.shownFamily) private var family

    private var theme: WidgetTheme { WidgetTheme(entry.theme, fullColor: false) }
    private func font(_ role: WidgetLockRole) -> Font { theme.style.lockFont(role) }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryInline: inline
            default: quickPlay
            }
        }
        .containerBackground(for: .widget) { Color.clear }
        .environment(\.widgetTheme, theme)
    }

    /// Play/Pause; with nothing in the player, Liked Songs shuffled.
    @ViewBuilder private var circular: some View {
        let np = entry.sidecar.nowPlaying
        let label = ZStack {
            AccessoryWidgetBackground()
            Image(systemName: np?.isPlaying == true ? "pause.fill" : "play.fill")
                .font(.system(size: 22, weight: .bold))
                .widgetAccentable()
        }
        if np != nil {
            Button(intent: ToggleMusicPlaybackIntent()) { label }
                .buttonStyle(.plain)
                .accessibilityLabel(np?.isPlaying == true ? "Pause" : "Play")
        } else if entry.sidecar.lastPlayed != nil {
            Button(intent: ResumeLastPlayedIntent()) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Resume")
        } else {
            Button(intent: PlayMusicSourceIntent(.liked)) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Shuffle Liked Songs")
        }
    }

    @ViewBuilder private var inline: some View {
        if let np = entry.sidecar.nowPlaying {
            OneOf(WidgetMusicText.inline(title: np.title, artist: np.artist)) { Text($0) }
                .widgetURL(URL(string: np.link))
        } else if let last = entry.sidecar.lastPlayed {
            OneOf(WidgetMusicText.inline(title: last.title, artist: last.artist)) { Text($0) }
                .widgetURL(URL(string: last.link))
        } else {
            Text("♪ nowfrog Music")
                .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        }
    }

    private var quickPlay: some View {
        let c = entry.quickPick
        return MusicPlayTap(collection: c) {
            HStack(spacing: 8) {
                Image(systemName: c.kind == .liked ? "shuffle.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .widgetAccentable()
                VStack(alignment: .leading, spacing: 1) {
                    Text(theme.kicker(c.kind == .liked ? "Shuffle" : "Quick play"))
                        .font(font(.caption))
                        .lineLimit(1)
                    Text(theme.titleText(c.title))
                        .font(font(.headline))
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .widgetAccentable()
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
    }
}
