import AppIntents
import SwiftUI
import WidgetKit
import NowfrogCore

// Tap counters, Now playing, Presence ticker, Shelf and Backlog wheel.

// MARK: - Tap counters

/// Today's counts with a +1 button each (`WidgetCounterPlusIntent`). Taps still waiting for the app are counted in.
struct TapCountersView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    private var counters: [WidgetCounter] { entry.moment.counters }

    var body: some View {
        if counters.isEmpty {
            NewEmpty(title: "Counters", symbol: "plus.circle", text: "No counters yet.")
        } else {
            switch family {
            case .systemSmall: small(counters[0])
            case .systemMedium:
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(counters.prefix(3).enumerated()), id: \.element.id) { i, c in column(c, index: i) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            default:
                VStack(alignment: .leading, spacing: 10) {
                    NewKicker(text: "Counters", symbol: "plus.circle")
                    ForEach(Array(counters.prefix(6).enumerated()), id: \.element.id) { i, c in row(c, index: i) }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func color(_ c: WidgetCounter, _ i: Int) -> Color {
        look.isCyber ? [Neon.cyan, Neon.yellow, Neon.magenta][i % 3] : (look.hex(c.colorHex) ?? look.accent)
    }

    private func small(_ c: WidgetCounter) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            NewKicker(text: c.name, symbol: c.symbol)
            Spacer(minLength: 0)
            WidgetLink(link: c.link) { count(c, size: 40, color: color(c, 0)) }
            HStack {
                if let goal = c.goal, goal > 0 {
                    NewBar(value: Double(entry.today(c)) / Double(goal), color: color(c, 0), height: 4)
                }
                Spacer(minLength: 8)
                plus(c, size: 36, color: color(c, 0))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func column(_ c: WidgetCounter, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: c.symbol).foregroundStyle(color(c, index))
                Text(look.headline(c.name)).lineLimit(2).minimumScaleFactor(0.85)
            }
            .font(look.caps(10))
            .foregroundStyle(look.label)
            WidgetLink(link: c.link) { count(c, size: 28, color: color(c, index)) }
            if let goal = c.goal, goal > 0 {
                NewBar(value: Double(entry.today(c)) / Double(goal), color: color(c, index), height: 3)
            }
            Spacer(minLength: 0)
            plus(c, size: 32, color: color(c, index))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ c: WidgetCounter, index: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: c.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color(c, index))
                .frame(width: 22)
                .widgetAccentable()
            WidgetLink(link: c.link) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(c.name).font(look.title(13)).foregroundStyle(look.primary).lineLimit(1).minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        count(c, size: 17, color: color(c, index)).fixedSize()
                    }
                    if let goal = c.goal, goal > 0 {
                        NewBar(value: Double(entry.today(c)) / Double(goal), color: color(c, index), height: 3)
                    }
                }
            }
            plus(c, size: 30, color: color(c, index))
        }
    }

    private func count(_ c: WidgetCounter, size: CGFloat, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text("\(entry.today(c))")
                .font(look.number(size))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .newGlow(color, look, radius: 6)
                .widgetAccentable()
            if let goal = c.goal, goal > 0 {
                Text("/\(goal)").font(look.body(max(10, size * 0.38))).foregroundStyle(look.tertiary).lineLimit(1)
            }
        }
    }

    private func plus(_ c: WidgetCounter, size: CGFloat, color: Color) -> some View {
        Button(intent: WidgetCounterPlusIntent(id: c.id)) {
            Image(systemName: "plus")
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(look.onAccent)
                .knockout(look.theme)
                .frame(width: size, height: size)
                .background(color, in: look.isCyber ? AnyShape(Rectangle()) : AnyShape(Circle()))
                .compositingGroup()
                .newGlow(color, look, radius: 5)
                .widgetAccentable()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add one to \(c.name)")
    }
}

// MARK: - Now playing

/// The track in nowfrog Music with its album art to the edges and a Play/Pause button
/// (`ToggleMusicPlaybackIntent`, run by the app). Without a track in the player: the track played last, "Last played",
/// whose button resumes it (`ResumeLastPlayedIntent`); with no history at all, Liked Songs shuffled. Never empty.
struct NowPlayingView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look
    /// Margins are off (the album art to the edges): the text keeps these from every edge.
    @Environment(\.widgetInsets) private var pad

    var body: some View {
        if let np = entry.sidecar.nowPlaying {
            ZStack(alignment: .bottomLeading) {
                NewBleed(image: np.image, title: np.title, symbol: "music.note")
                if family == .systemSmall {
                    // small: the button up in the corner, so the title has the whole width (a veil at the top too,
                    // so the label reads on a light cover)
                    if look.fullColor {
                        LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .center)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .top) {
                            nowKicker(np)
                            Spacer(minLength: 4)
                            playButton(np, size: 34)
                        }
                        Spacer(minLength: 0)
                        nowText(np)
                    }
                    .padding(pad)
                } else {
                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            nowKicker(np)
                            nowText(np)
                        }
                        Spacer(minLength: 0)
                        playButton(np, size: 48)
                    }
                    .padding(pad)
                }
            }
            .environment(\.colorScheme, .dark)
            .widgetURL(URL(string: np.link))
        } else if let last = entry.sidecar.lastPlayed {
            idle(image: last.image, kicker: "Last played", title: last.title, subtitle: last.artist,
                 symbol: "play.fill", label: "Resume") {
                badge in Button(intent: ResumeLastPlayedIntent()) { badge }
            }
            .widgetURL(URL(string: last.link))
        } else {
            let liked = entry.sidecar.musicShelf?.liked
            idle(image: liked?.image, kicker: "Shuffle", title: liked?.title ?? "Liked Songs",
                 subtitle: liked?.subtitle ?? "nowfrog Music", symbol: "shuffle", label: "Shuffle Liked Songs") {
                badge in Button(intent: PlayMusicSourceIntent(.liked)) { badge }
            }
            .widgetURL(URL(string: WidgetSnapshotBuilder.musicLink))
        }
    }

    /// Nothing in the player: a picture to the edges, what it is and a button that starts it without opening nowfrog.
    private func idle<B: View>(image: String?, kicker: String, title: String, subtitle: String, symbol: String,
                               label: String, @ViewBuilder button: (AnyView) -> B) -> some View {
        let size: CGFloat = family == .systemSmall ? 34 : 48
        let badge = AnyView(Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(.black)
            .knockout(look.theme)
            .frame(width: size, height: size)
            .background(look.isCyber ? Neon.cyan : Color.white, in: Circle())
            .compositingGroup()
            .newGlow(Neon.cyan, look, radius: 6)
            .widgetAccentable())
        let kickerText = Text(look.kicker(kicker))
            .font(look.caps(10))
            .tracking(look.tracking)
            .foregroundStyle(look.isCyber ? Neon.magenta : look.onPictureSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        let text = VStack(alignment: .leading, spacing: 2) {
            Text(look.headline(title))
                .font(look.heading(family == .systemSmall ? 15 : 20))
                .foregroundStyle(look.onPicture)
                .lineLimit(3)
                .minimumScaleFactor(0.75)
                .layoutPriority(1)
            Text(subtitle)
                .font(look.body(11))
                .foregroundStyle(look.onPictureSecondary)
                .lineLimit(1)
        }
        let tap = button(badge).buttonStyle(.plain).accessibilityLabel(label)
        return ZStack(alignment: .bottomLeading) {
            NewBleed(image: image, title: title, symbol: "music.note")
            if family == .systemSmall {
                if look.fullColor {
                    LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .center)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top) {
                        kickerText
                        Spacer(minLength: 4)
                        tap
                    }
                    Spacer(minLength: 0)
                    text
                }
                .padding(pad)
            } else {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        kickerText
                        text
                    }
                    Spacer(minLength: 0)
                    tap
                }
                .padding(pad)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func nowKicker(_ np: WidgetNowPlaying) -> some View {
        Text(look.kicker(np.isPlaying ? "Now playing" : "Paused"))
            .font(look.caps(10))
            .tracking(look.tracking)
            .foregroundStyle(look.isCyber ? Neon.magenta : look.onPictureSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private func nowText(_ np: WidgetNowPlaying) -> some View {
        // "(feat. …)" moves to the artist line, so the title keeps two readable lines instead of three squeezed ones
        let (title, featuring) = Self.splitFeaturing(np.title)
        let artist = featuring.map { np.artist.isEmpty ? $0 : "\(np.artist) · \($0)" } ?? np.artist
        return VStack(alignment: .leading, spacing: 2) {
            Text(look.headline(title))
                .font(look.heading(family == .systemSmall ? 15 : 20))
                .foregroundStyle(look.onPicture)
                .lineLimit(2)
                .lineSpacing(2)
                .minimumScaleFactor(0.85)
                .layoutPriority(1)
            Text(artist)
                .font(look.body(11))
                .foregroundStyle(look.onPictureSecondary)
                .lineLimit(1)
        }
    }

    /// "Song (feat. A)" / "Song [ft. A]" / "Song feat. A" -> ("Song", "feat. A").
    static func splitFeaturing(_ title: String) -> (String, String?) {
        let pattern = #"\s*[\(\[]?\s*\b(feat\.?|ft\.?|featuring)\s+([^\)\]]+)[\)\]]?\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let whole = Range(m.range, in: title), let who = Range(m.range(at: 2), in: title) else { return (title, nil) }
        let head = title[..<whole.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty else { return (title, nil) }
        return (head, "feat. " + title[who].trimmingCharacters(in: .whitespaces))
    }

    private func playButton(_ np: WidgetNowPlaying, size: CGFloat) -> some View {
        Button(intent: ToggleMusicPlaybackIntent()) {
            Image(systemName: np.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(.black)
                .knockout(look.theme)
                .frame(width: size, height: size)
                .background(look.isCyber ? Neon.cyan : Color.white, in: Circle())
                .compositingGroup()
                .newGlow(Neon.cyan, look, radius: 6)
                .widgetAccentable()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(np.isPlaying ? "Pause" : "Play")
    }
}

// MARK: - Presence ticker

/// Followers and citations like a stock ticker: the number, the change (▲/▼) and a sparkline. The order moves on
/// every 15 minutes (timeline entries), so the tape seems to run.
struct TickerView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    private var rows: [WidgetTickerRow] {
        let all = entry.sidecar.ticker
        guard all.count > 1 else { return all }
        let step = max(0, Int(entry.date.timeIntervalSince(entry.sidecar.generatedAt) / 900))
        let k = step % all.count
        return Array(all[k...] + all[..<k])
    }

    var body: some View {
        if rows.isEmpty {
            NewEmpty(title: "Presence", symbol: "chart.line.uptrend.xyaxis", text: "No readings yet.")
        } else {
            let limit = family == .systemSmall ? 2 : (family == .systemMedium ? 3 : 6)
            VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
                HStack {
                    NewKicker(text: "Presence", symbol: "chart.line.uptrend.xyaxis")
                    Spacer(minLength: 4)
                    if family != .systemSmall { Text(tape).font(look.body(10).monospaced()).foregroundStyle(look.tertiary).lineLimit(1) }
                }
                ForEach(Array(rows.prefix(limit))) { r in
                    TickerRowView(row: r, compact: family == .systemSmall)
                    if r.id != rows.prefix(limit).last?.id { Rectangle().fill(look.hairline).frame(height: 1) }
                }
                Spacer(minLength: 0)
            }
        }
    }

    /// "YT 1.2K ▲32 · IG 860 ▼4" for what does not fit as rows.
    private var tape: String {
        rows.map { r in
            let arrow = (r.delta ?? 0) > 0 ? "▲" : ((r.delta ?? 0) < 0 ? "▼" : "•")
            return "\(String(r.platform.prefix(2)).uppercased()) \(WidgetText.compact(r.value)) \(arrow)"
        }.joined(separator: " · ")
    }
}

struct TickerRowView: View {
    let row: WidgetTickerRow
    let compact: Bool
    @Environment(\.newLook) private var look

    var body: some View {
        let d = row.delta ?? 0
        let color = d > 0 ? look.good : (d < 0 ? look.bad : look.tertiary)
        WidgetLink(link: row.link) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(look.headline(row.platform)).font(look.title(compact ? 11 : 13)).foregroundStyle(look.primary).lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(look.headline(row.label)).font(look.caps(8.5)).foregroundStyle(look.tertiary).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(minWidth: compact ? 0 : 84, alignment: .leading)
                if !compact {
                    TickerSparkline(values: row.spark)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .newGlow(color, look, radius: 3)
                        .frame(height: 22)
                        .widgetAccentable()
                }
                Spacer(minLength: 0)
                // numbers never truncate
                VStack(alignment: .trailing, spacing: 0) {
                    Text(WidgetText.compact(row.value))
                        .font(look.number(compact ? 14 : 16))
                        .foregroundStyle(look.primary)
                        .lineLimit(1)
                    if row.delta != nil {
                        Text((d > 0 ? "▲ " : (d < 0 ? "▼ " : "")) + WidgetText.signed(d))
                            .font(look.body(10).monospacedDigit())
                            .foregroundStyle(color)
                            .lineLimit(1)
                    }
                }
                .fixedSize()
                .layoutPriority(1)
            }
        }
    }
}

/// A polyline through 0…1 values, oldest on the left.
struct TickerSparkline: Shape {
    let values: [Double]

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard values.count > 1 else {
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
        for (i, v) in values.enumerated() {
            let pt = CGPoint(x: rect.minX + rect.width * CGFloat(i) / CGFloat(values.count - 1),
                             y: rect.maxY - rect.height * CGFloat(min(1, max(0, v))))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

// MARK: - Shelf

/// The books being read as spines on a shelf, each filled up to its progress; the bigger sizes list them too.
struct ShelfView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    private var books: [WidgetItem] { entry.sidecar.shelf.isEmpty ? entry.moment.books : entry.sidecar.shelf }

    var body: some View {
        if books.isEmpty {
            NewEmpty(title: "Shelf", symbol: "books.vertical", text: "Not reading anything.")
        } else {
            switch family {
            case .systemSmall:
                VStack(alignment: .leading, spacing: 6) {
                    NewKicker(text: "Reading", symbol: "books.vertical")
                    shelf(Array(books.prefix(3)), spineWidth: 26)
                }
            case .systemMedium:
                HStack(spacing: 14) {
                    shelf(Array(books.prefix(5)), spineWidth: 24)
                        .frame(maxWidth: 160)
                    detail(books[0])
                }
            default:
                VStack(alignment: .leading, spacing: 10) {
                    NewKicker(text: "Reading", symbol: "books.vertical")
                    shelf(Array(books.prefix(family.isPage ? 8 : 6)), spineWidth: 30)
                        .frame(height: family.isPage ? 220 : 130)
                    ForEach(Array(books.prefix(family.isPage ? 6 : 3))) { b in
                        WidgetLink(link: b.link) { listRow(b) }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func shelf(_ items: [WidgetItem], spineWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(items) { b in
                    WidgetLink(link: b.link) {
                        BookSpine(item: b)
                            .frame(width: spineWidth)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                Spacer(minLength: 0)
            }
            Rectangle()
                .fill(look.isCyber ? Neon.magenta : (look.theme.paper ? look.primary : (look.fullColor ? Color(red: 0.55, green: 0.38, blue: 0.24) : .white)))
                .frame(height: 4)
                .newGlow(Neon.magenta, look, radius: 4)
                .widgetAccentable()
        }
    }

    private func detail(_ b: WidgetItem) -> some View {
        WidgetLink(link: b.link) {
            VStack(alignment: .leading, spacing: 4) {
                NewKicker(text: "Reading", symbol: "book")
                Text(look.headline(b.title)).font(look.heading(17)).foregroundStyle(look.primary).lineLimit(3).minimumScaleFactor(0.75)
                Text(b.subtitle).font(look.body(11)).foregroundStyle(look.secondary).lineLimit(1)
                if let p = b.progress {
                    NewBar(value: p, height: 4)
                    Text("\(Int((p * 100).rounded()))%").font(look.caps(10)).foregroundStyle(look.tag)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func listRow(_ b: WidgetItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(b.title).font(look.title(13)).foregroundStyle(look.primary).lineLimit(1).minimumScaleFactor(0.85)
                    .layoutPriority(1)
                Text(b.subtitle).font(look.body(11)).foregroundStyle(look.secondary).lineLimit(1)
                Spacer(minLength: 4)
                if let p = b.progress { Text("\(Int((p * 100).rounded()))%").font(look.body(11).monospacedDigit()).foregroundStyle(look.tag) }
            }
            if let p = b.progress { NewBar(value: p, height: 3) }
        }
    }
}

/// A book's spine: its cover (or its colour), the title up the spine, and the read part lit from the bottom.
struct BookSpine: View {
    let item: WidgetItem
    @Environment(\.newLook) private var look

    var body: some View {
        // heights vary a little per book, like a real shelf
        let sum = item.title.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        let height = 0.74 + Double(abs(sum) % 26) / 100
        GeometryReader { geo in
            let h = geo.size.height * height
            ZStack(alignment: .bottom) {
                if look.textOnly {
                    Rectangle().fill(look.chip)
                } else {
                    NewCover(image: item.image, title: item.title, symbol: "book.closed", corner: 0, showsTitle: false)
                    if look.fullColor { Rectangle().fill(Color.black.opacity(0.35)) }
                }
                // the part read
                Rectangle()
                    .fill(look.accent.opacity(look.textOnly ? 0.35 : 0.45))
                    .frame(height: h * CGFloat(min(1, max(0, item.progress ?? 0))))
                    .widgetAccentable()
                Text(look.headline(item.title))
                    .font(look.title(10))
                    .foregroundStyle(look.textOnly ? look.primary : look.onPicture)
                    .lineLimit(1)
                    // shrinks to the spine's length instead of running off it
                    .minimumScaleFactor(0.5)
                    .frame(width: max(1, h - 8), height: geo.size.width)
                    .rotationEffect(.degrees(-90))
                    .frame(width: geo.size.width, height: h)
            }
            .frame(width: geo.size.width, height: h)
            .clipShape(.rect(cornerRadius: look.smallCorner / 2, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: look.smallCorner / 2).strokeBorder(look.hairline, lineWidth: 1))
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

// MARK: - Backlog wheel

/// A game or film from the backlog and the watchlist; "Spin" (`SpinWheelIntent`) picks another.
struct WheelView: View {
    let entry: NewEntry
    let family: WidgetFamily
    @Environment(\.newLook) private var look

    var body: some View {
        if let pick = entry.wheelPick {
            switch family {
            case .systemSmall:
                VStack(alignment: .leading, spacing: 6) {
                    WidgetLink(link: pick.link) {
                        NewCover(image: pick.image, title: pick.title, symbol: NewCover.symbol(pick.kind))
                    }
                    HStack(spacing: 6) {
                        Text(look.headline(pick.title)).font(look.title(12)).foregroundStyle(look.primary).lineLimit(2)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 0)
                        spin(size: 30, label: false)
                    }
                }
            case .systemMedium:
                HStack(spacing: 14) {
                    WidgetLink(link: pick.link) {
                        NewCover(image: pick.image, title: pick.title, symbol: NewCover.symbol(pick.kind))
                            .aspectRatio(2 / 3, contentMode: .fit)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        NewKicker(text: pick.kind == .game ? "Play next" : "Watch next", symbol: "dice")
                        Text(look.headline(pick.title)).font(look.heading(19)).foregroundStyle(look.primary).lineLimit(3)
                            .minimumScaleFactor(0.75)
                        Text(pick.subtitle).font(look.body(11)).foregroundStyle(look.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        spin(size: 34, label: true)
                    }
                }
            default:
                VStack(alignment: .leading, spacing: 10) {
                    NewKicker(text: pick.kind == .game ? "Play next" : "Watch next", symbol: "dice")
                    HStack(alignment: .top, spacing: 14) {
                        WidgetLink(link: pick.link) {
                            NewCover(image: pick.image, title: pick.title, symbol: NewCover.symbol(pick.kind))
                                .aspectRatio(2 / 3, contentMode: .fit)
                                .frame(maxHeight: 190)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(look.headline(pick.title)).font(look.heading(22)).foregroundStyle(look.primary).lineLimit(4)
                                .minimumScaleFactor(0.75)
                            Text(pick.subtitle).font(look.body(12)).foregroundStyle(look.secondary).lineLimit(1)
                            Text("\(entry.sidecar.backlog.count) in the wheel").font(look.caps(10)).foregroundStyle(look.tertiary)
                            Spacer(minLength: 0)
                            spin(size: 38, label: true)
                        }
                    }
                    Rectangle().fill(look.hairline).frame(height: 1)
                    NewKicker(text: "Also waiting", symbol: "tray.full")
                    HStack(spacing: 8) {
                        ForEach(Array(entry.sidecar.backlog.filter { $0.id != pick.id || $0.kind != pick.kind }.prefix(4))) { i in
                            WidgetLink(link: i.link) {
                                NewCover(image: i.image, title: i.title, symbol: NewCover.symbol(i.kind), corner: look.smallCorner)
                                    .aspectRatio(2 / 3, contentMode: .fit)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            NewEmpty(title: "Backlog wheel", symbol: "dice", text: "Your backlog and watchlist are empty.")
        }
    }

    private func spin(size: CGFloat, label: Bool) -> some View {
        Button(intent: SpinWheelIntent()) {
            HStack(spacing: 6) {
                Image(systemName: "dice.fill").font(.system(size: size * 0.45, weight: .bold))
                if label { Text(look.headline("Spin")).font(look.caps(12)) }
            }
            .foregroundStyle(look.onAccent)
            .knockout(look.theme)
            .frame(minWidth: size, minHeight: size)
            .padding(.horizontal, label ? 12 : 0)
            .background(look.accent, in: Capsule())
            .compositingGroup()
            .newGlow(look.accent, look, radius: 5)
            .widgetAccentable()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Spin the backlog wheel")
    }
}
