import SwiftUI
import NowfrogCore

// MARK: Building blocks

extension TodayCard {
    var symbol: String {
        switch self {
        case .lifeClock: return "hourglass"
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .tvShows: return "tv"
        case .music: return "music.note"
        case .books: return "book.closed.fill"
        case .games: return "gamecontroller.fill"
        case .counters: return "plus.circle.fill"
        case .subscriptions: return "creditcard.fill"
        case .social: return "paperplane.fill"
        case .rss: return "dot.radiowaves.up.forward"
        case .presence: return "chart.line.uptrend.xyaxis"
        case .shop: return "bag.fill"
        case .movies: return "film"
        case .activity: return "waveform.path.ecg"
        case .voiceMemos: return "waveform"
        }
    }

    @MainActor var tint: [Color] {
        if let s = section { return SectionRegistry.entry(s).tint }
        return self == .lifeClock ? [Color(hex: 0x34c759), Color(hex: 0x0e4a25)] : [Color(hex: 0x8e8e93), Color(hex: 0x3a3a3c)]
    }
}

/// The small rounded icon of a card, in its section's colours.
struct TodayCardIcon: View {
    let card: TodayCard
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: card.tint, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: card.symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// Opens the card's section: pushed on Today's stack, Music full screen, the Life Clock and Activity their own pages.
/// A card's rows open their own item instead (`ItemLink`).
struct TodayOpen<Content: View>: View {
    let card: TodayCard
    @ViewBuilder let label: Content
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        switch card {
        case .music:
            Button { env.openMusic() } label: { label.contentShape(.rect) }
                .buttonStyle(.plain)
        case .lifeClock:
            NavigationLink { LifeClockView() } label: { label.contentShape(.rect) }
                .buttonStyle(.plain)
        case .activity:
            NavigationLink { ActivityView() } label: { label.contentShape(.rect) }
                .buttonStyle(.plain)
        default:
            if let s = card.section {
                NavigationLink(value: ShellRoute.section(s)) { label.contentShape(.rect) }
                    .buttonStyle(.plain)
            } else {
                label
            }
        }
    }
}

/// A Today card: header (icon, title, a short summary, chevron) that opens the section, then the card's rows.
struct TodayCardFrame<Content: View>: View {
    let card: TodayCard
    var summary: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TodayOpen(card: card) {
                HStack(spacing: 10) {
                    TodayCardIcon(card: card)
                    Text(card.title).font(.headline)
                    Spacer(minLength: 8)
                    if let summary {
                        Text(summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            content
        }
        .card()
    }
}

/// A plain row inside a card: a title and a detail line, optional trailing text.
struct TodayRow: View {
    let title: String
    var detail: String? = nil
    var trailing: String? = nil
    var trailingColor: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).font(.subheadline).foregroundStyle(trailingColor).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum TodayFormat {
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// "Today", "Tomorrow", "Thu 10 Dec".
    static func day(_ d: Date, now: Date) -> String {
        let cal = Calendar.autoupdatingCurrent
        if cal.isDate(d, inSameDayAs: now) { return "Today" }
        if let t = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: t) { return "Tomorrow" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    static func compact(_ v: Double) -> String { v.formatted(.number.notation(.compactName).precision(.fractionLength(0...1))) }

    static func signed(_ v: Double) -> String { (v > 0 ? "+" : v < 0 ? "−" : "±") + compact(abs(v)) }

    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n) " + (n == 1 ? one : (many ?? one + "s"))
    }
}

// MARK: Life Clock (compact)

struct TodayLifeClockCard: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let profile = env.profile.profile {
            let now = Date()
            let clock = profile.lifeClock(now: now)
            TodayOpen(card: .lifeClock) {
                HStack(spacing: 10) {
                    TodayCardIcon(card: .lifeClock)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let a = clock.yearsAndDays(at: context.date)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(a.years)y \(a.days)d")
                                .font(.system(.headline, design: .rounded).weight(.bold))
                            Text(ProfileFormat.clock(a))
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .foregroundStyle(LifeClockPalette.gradient)
                        }
                        .monospacedDigit()
                        .lineLimit(1)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Life Clock: \(a.years) years and \(a.days) days")
                    }
                    Spacer(minLength: 8)
                    Text("≈ \(clock.weeksLeft(at: now).formatted()) weeks left")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .card()
            }
        } else {
            LifeClockCard()
        }
    }
}

// MARK: Calendar

struct TodayCalendarCard: View {
    let agenda: TodayAgenda
    let now: Date
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let summary = agenda.today.isEmpty ? "Nothing else today" : TodayFormat.plural(agenda.today.count, "event")
        TodayCardFrame(card: .calendar, summary: summary) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(agenda.today.prefix(4)) { o in
                    ItemLink(route: .event(o.event.id, start: o.start)) {
                        row(o, isNext: agenda.nextIsToday && agenda.next?.id == o.id)
                    }
                }
                if agenda.today.count > 4 {
                    TodayOpen(card: .calendar) {
                        Text("+\(agenda.today.count - 4) more").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !agenda.nextIsToday, let next = agenda.next {
                    if !agenda.today.isEmpty { Divider() }
                    let when = TodayFormat.day(next.start, now: now) + (next.isAllDay ? "" : " · " + TodayFormat.time(next.start))
                    ItemLink(route: .event(next.event.id, start: next.start)) {
                        TodayRow(title: next.event.title.isEmpty ? "Untitled" : next.event.title, detail: "Next · " + when)
                    }
                }
            }
        }
    }

    private func row(_ o: EventOccurrence, isNext: Bool) -> some View {
        let time = o.isAllDay ? "All day" : TodayFormat.time(o.start) + " – " + TodayFormat.time(o.end)
        let place = o.event.location.isEmpty ? time : time + " · " + o.event.location
        return HStack(spacing: 10) {
            Capsule().fill(env.calendar.color(o.event)).frame(width: 4, height: 30)
            TodayRow(title: o.event.title.isEmpty ? "Untitled" : o.event.title, detail: place,
                     trailing: isNext ? "Next" : (o.start <= now && !o.isAllDay ? "Now" : nil),
                     trailingColor: .accentColor)
        }
    }
}

// MARK: Reminders

struct TodayRemindersCard: View {
    let summary: TodayReminders
    let now: Date
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let text = summary.overdue > 0 ? "\(summary.total) due · \(summary.overdue) overdue" : "\(summary.total) due"
        TodayCardFrame(card: .reminders, summary: text) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(summary.items) { r in
                    HStack(spacing: 10) {
                        Button {
                            env.reminders.toggleCompleted(r)
                        } label: {
                            Image(systemName: r.isCompleted ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(r.isCompleted ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Complete \(r.title)")
                        ItemLink(route: .reminder(r.id)) {
                            TodayRow(title: r.title, detail: due(r),
                                     trailing: r.flagged ? "⚑" : nil, trailingColor: .orange)
                        }
                    }
                }
                if summary.total > summary.items.count {
                    Text("+\(summary.total - summary.items.count) more").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func due(_ r: Reminder) -> String {
        guard let d = r.due else { return "" }
        let overdue = ReminderQueries.isOverdue(r, now: now, calendar: .autoupdatingCurrent)
        let day = TodayFormat.day(d.date, now: now)
        let text = d.hasTime ? day + " · " + TodayFormat.time(d.date) : day
        return overdue ? "Overdue · " + text : text
    }
}

// MARK: Subscriptions

struct TodayRenewalsCard: View {
    let renewals: [UpcomingRenewal]

    var body: some View {
        TodayCardFrame(card: .subscriptions, summary: "Next 7 days") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(renewals.prefix(4), id: \.subscription.id) { r in
                    ItemLink(route: .subscription(r.subscription.id)) {
                        TodayRow(title: r.subscription.name, detail: r.subscription.amount.money(r.subscription.currency),
                                 trailing: when(r.daysAway), trailingColor: r.daysAway <= 1 ? .orange : .secondary)
                    }
                }
                if renewals.count > 4 {
                    TodayOpen(card: .subscriptions) {
                        Text("+\(renewals.count - 4) more").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func when(_ days: Int) -> String {
        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        default: return "In \(days) days"
        }
    }
}

// MARK: Counters

struct TodayCountersCard: View {
    let rows: [TodayCounterRow]
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        TodayCardFrame(card: .counters, summary: "Today") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { row in
                    HStack(spacing: 10) {
                        ItemLink(route: .counter(row.id)) {
                            HStack(spacing: 10) {
                                Image(systemName: row.symbol)
                                    .foregroundStyle(Color(lifeHex: row.colorHex))
                                    .frame(width: 24)
                                Text(row.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(row.goal.map { "\(row.today)/\($0)" } ?? "\(row.today)")
                                    .font(.headline)
                                    .monospacedDigit()
                                    .foregroundStyle(row.goal.map { row.today >= $0 } ?? false ? Color.green : Color.primary)
                            }
                        }
                        Button {
                            if let c = env.counters.counter(row.id) { env.counters.add(1, to: c) }
                        } label: {
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.bold))
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .tint(Color(lifeHex: row.colorHex))
                        .accessibilityLabel("Add one to \(row.name)")
                    }
                }
            }
        }
    }
}

// MARK: Music

struct TodayMusicCard: View {
    let music: TodayMusicSnapshot?
    let weekly: TodayMusicSnapshot.Weekly?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let recent = music?.recent ?? []
        TodayCardFrame(card: .music, summary: recent.isEmpty ? nil : "Continue listening") {
            VStack(alignment: .leading, spacing: 10) {
                if let first = recent.first {
                    TodayOpen(card: .music) {
                        HStack(spacing: 10) {
                            TodayArtwork(url: first.artworkUrl, size: 52)
                            TodayRow(title: first.title, detail: first.artist)
                        }
                    }
                }
                if recent.count > 1 {
                    TodayOpen(card: .music) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recent.dropFirst().prefix(7)) { item in
                                    TodayArtwork(url: item.artworkUrl, size: 48)
                                        .accessibilityLabel("\(item.title), \(item.artist)")
                                }
                            }
                        }
                        .scrollDisabled(recent.count < 6)
                    }
                }
                if let weekly {
                    Button {
                        Task {
                            env.openMusic()
                            if let m = await env.ensureMusic() { m.ui.open(.mix(id: weekly.id)) }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.title3)
                                .foregroundStyle(.purple)
                                .frame(width: 52)
                            TodayRow(title: weekly.title, detail: weekly.subtitle, trailing: "New this week")
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct TodayArtwork: View {
    let url: String?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(Color(.tertiarySystemFill))
                .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
    }
}

// MARK: TV Shows

struct TodayTVCard: View {
    let tv: TodayTV

    var body: some View {
        let summary = tv.airingToday.isEmpty ? "Next Up" : TodayFormat.plural(tv.airingToday.count, "new episode")
        TodayCardFrame(card: .tvShows, summary: summary) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(tv.airingToday) { a in
                    ItemLink(route: .tvShow(a.show.id.key)) {
                        HStack(spacing: 10) {
                            TVPoster(url: a.show.image?.best, name: a.show.name, width: 34)
                            TodayRow(title: a.show.name, detail: episode(a.episode),
                                     trailing: a.aired ? "Out today" : TodayFormat.time(a.date),
                                     trailingColor: a.aired ? .green : .secondary)
                        }
                    }
                }
                ForEach(tv.nextUp) { n in
                    ItemLink(route: .tvShow(n.show.id.key)) {
                        HStack(spacing: 10) {
                            TVPoster(url: n.show.image?.best, name: n.show.name, width: 34)
                            TodayRow(title: n.show.name, detail: episode(n.episode),
                                     trailing: n.left > 0 ? "+\(n.left) left" : nil)
                        }
                    }
                }
            }
        }
    }

    private func episode(_ e: Episode) -> String {
        e.name.isEmpty ? e.key.code : e.key.code + " · " + e.name
    }
}

// MARK: Movies

struct TodayMovieCard: View {
    let movie: Movie
    let watchlistCount: Int
    /// The list the pick comes from (the detail's context: its date, "Watched it", "Remove from this list").
    var list: String?

    var body: some View {
        TodayCardFrame(card: .movies, summary: "Tonight's pick") {
            ItemLink(route: .movie(movie.id, list: list)) {
                HStack(alignment: .top, spacing: 12) {
                    MoviePoster(path: movie.posterPath, size: .w185, corner: 8)
                        .frame(width: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(movie.title).font(.body.weight(.semibold)).lineLimit(2)
                        Text(movie.metaLine).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Text("From your watchlist · \(TodayFormat.plural(watchlistCount, "film"))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: Books

struct TodayBooksCard: View {
    let books: [Book]

    var body: some View {
        TodayCardFrame(card: .books, summary: "Reading") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(books) { b in
                    ItemLink(route: .book(b.id)) {
                        HStack(spacing: 12) {
                            BookCoverView(book: b, maxPixel: 160, cornerRadius: 5)
                                .frame(width: 36, height: 54)
                            VStack(alignment: .leading, spacing: 4) {
                                TodayRow(title: b.title, detail: b.firstAuthor,
                                         trailing: b.progress.map { "\(Int(($0 * 100).rounded()))%" })
                                if let p = b.progress {
                                    ProgressView(value: p).tint(Color(hex: 0xf2a23a))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: Games

struct TodayGamesCard: View {
    let games: [GameRecord]

    var body: some View {
        TodayCardFrame(card: .games, summary: "Playing") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(games) { g in
                    ItemLink(route: .game(g.id)) {
                        HStack(spacing: 12) {
                            GameCoverView(game: g, px: 160, corner: 5)
                                .frame(width: 40, height: 54)
                            TodayRow(title: g.title, detail: g.platform)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Social

struct TodaySocialCard: View {
    let social: TodaySocial

    var body: some View {
        let summary = social.overdue.isEmpty ? TodayFormat.plural(social.scheduledToday.count, "post") + " today"
            : "\(social.overdue.count) overdue"
        TodayCardFrame(card: .social, summary: summary) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(social.scheduledToday.prefix(3)) { d in
                    ItemLink(route: .socialPost(d.ref)) {
                        TodayRow(title: line(d), detail: d.channelName, trailing: d.scheduledAt.map(TodayFormat.time))
                    }
                }
                if !social.overdue.isEmpty {
                    let missed = social.overdue
                    ItemLink(route: missed.count == 1 ? ItemRoute.socialPost(missed[0].ref) : nil, fallback: .social) {
                        Label("\(TodayFormat.plural(missed.count, "post")) missed their time", systemImage: "exclamationmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private func line(_ d: SocialDraft) -> String {
        let t = d.text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Post without text" : t
    }
}

// MARK: Shop

struct TodayShopCard: View {
    let shop: TodayShop
    let now: Date

    private var summary: String {
        var parts: [String] = []
        if shop.listed > 0 { parts.append("\(shop.listed) listed") }
        if shop.sold > 0 { parts.append("\(shop.sold) sold") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        TodayCardFrame(card: .shop, summary: summary) {
            VStack(alignment: .leading, spacing: 8) {
                if shop.soldAmount > 0 {
                    TodayOpen(card: .shop) {
                        Text("\(shop.soldAmount.money("EUR")) from sales this week")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
                ForEach(shop.recent.prefix(3)) { e in
                    ItemLink(route: Int(e.itemId).map(ItemRoute.shopItem), fallback: .shop) {
                        TodayRow(title: e.title, detail: e.kind == .sold ? "Sold" : "Listed",
                                 trailing: TodayFormat.day(e.at, now: now))
                    }
                }
            }
        }
    }
}

// MARK: Presence

struct TodayPresenceCard: View {
    let rows: [TodayPresenceRow]

    var body: some View {
        TodayCardFrame(card: .presence, summary: "Since yesterday") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { r in
                    ItemLink(route: .presence(r.platform.rawValue)) {
                        HStack(spacing: 10) {
                            Image(systemName: r.platform.symbol)
                                .foregroundStyle(r.platform.tint)
                                .frame(width: 24)
                            TodayRow(title: r.platform.name, detail: "\(TodayFormat.compact(r.value)) \(r.metric.label.lowercased())",
                                     trailing: r.delta.map(TodayFormat.signed),
                                     trailingColor: (r.delta ?? 0) > 0 ? .green : (r.delta ?? 0) < 0 ? .red : .secondary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: RSS

struct TodayRSSCard: View {
    let unread: Int
    let today: Int
    let top: [RSSRow]

    var body: some View {
        let summary = today > 0 ? "\(unread) unread · \(today) today" : "\(unread) unread"
        TodayCardFrame(card: .rss, summary: summary) {
            if !top.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(top) { row in
                        ItemLink(route: .rssArticle(row.article.id)) {
                            TodayRow(title: row.article.title.isEmpty ? "Untitled" : row.article.title, detail: row.feedTitle)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Activity

struct TodayActivityCard: View {
    let activity: TodayActivitySummary

    var body: some View {
        TodayCardFrame(card: .activity, summary: "Today \(activity.today) · Yesterday \(activity.yesterday)") {
            TodayOpen(card: .activity) { rows }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(activity.rows.prefix(6)) { r in
                let title = SectionRegistry.entry(r.section).title
                HStack {
                    Text(title).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(r.today)").font(.headline).monospacedDigit()
                    Text("\(r.yesterday)")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title): \(r.today) today, \(r.yesterday) yesterday")
            }
        }
    }
}
