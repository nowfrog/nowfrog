import AppIntents
import SwiftUI
import WidgetKit
import NowfrogCore

// MARK: - Shared pieces

/// "Thursday" over "24 December", and how many reminders are due.
struct DayHeader: View {
    let moment: WidgetMoment
    var big: CGFloat = 22

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(moment.date.formatted(.dateTime.weekday(.wide)))
                    .font(WidgetFonts.display(big))
                    .widgetAccentable()
                Text(moment.date.formatted(.dateTime.day().month(.wide)))
                    .font(WidgetFonts.label(big * 0.55))
                    .foregroundStyle(WidgetPalette.secondary)
            }
            Spacer(minLength: 4)
            DuePill(moment: moment)
        }
        .foregroundStyle(.white)
    }
}

struct DuePill: View {
    let moment: WidgetMoment

    var body: some View {
        if moment.dueCount > 0 {
            WidgetLink(link: OpenLinkText.section(.reminders)) {
                HStack(spacing: 3) {
                    Image(systemName: moment.overdueCount > 0 ? "exclamationmark.circle.fill" : "checklist")
                    Text("\(moment.dueCount) due")
                }
                .font(WidgetFonts.title(11))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .foregroundStyle(moment.overdueCount > 0 ? WidgetPalette.warn : .white)
                .background(.white.opacity(0.14), in: .capsule)
                .widgetAccentable()
            }
        }
    }
}

struct EventRow: View {
    let event: WidgetEvent
    let now: Date
    var size: CGFloat = 13

    var body: some View {
        WidgetLink(link: event.link) {
            HStack(spacing: 8) {
                Capsule()
                    .fill(WidgetPalette.hex(event.colorHex) ?? WidgetPalette.accent)
                    .frame(width: 4, height: size + 6)
                    .widgetAccentable()
                Text(event.title)
                    .font(WidgetFonts.title(size))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(WidgetText.eventTime(event, now: now))
                    .font(WidgetFonts.label(size - 2))
                    .foregroundStyle(WidgetPalette.secondary)
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
        }
    }
}

/// A reminder with its check circle (an interactive intent) and its title (opens it in the app).
struct ReminderRow: View {
    let reminder: WidgetReminder
    let now: Date
    var size: CGFloat = 13

    var body: some View {
        let overdue = reminder.isOverdue(at: now, calendar: .autoupdatingCurrent)
        HStack(spacing: 8) {
            Button(intent: CompleteReminderIntent(id: reminder.id)) {
                Image(systemName: "circle")
                    .font(.system(size: size + 3, weight: .medium))
                    .foregroundStyle(overdue ? WidgetPalette.warn : WidgetPalette.secondary)
                    .widgetAccentable()
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(reminder.title)")
            WidgetLink(link: reminder.link) {
                HStack(spacing: 4) {
                    Text(reminder.title)
                        .font(WidgetFonts.title(size))
                        .lineLimit(1)
                    if reminder.flagged {
                        Image(systemName: "flag.fill").font(.system(size: size - 4)).foregroundStyle(WidgetPalette.warn)
                    }
                    Spacer(minLength: 4)
                    Text(WidgetText.due(reminder, now: now))
                        .font(WidgetFonts.label(size - 2))
                        .foregroundStyle(overdue ? WidgetPalette.warn : WidgetPalette.secondary)
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
            }
        }
    }
}

/// Today's events, then the reminders due (then undated ones), up to `limit` rows; "All clear" when empty.
struct AgendaList: View {
    let moment: WidgetMoment
    let limit: Int
    var size: CGFloat = 13

    var body: some View {
        let events = Array(moment.agenda.prefix(max(1, limit / 2 + limit % 2)))
        let reminderSlots = limit - min(events.count, limit)
        let reminders = Array((moment.dueReminders + moment.undatedReminders).prefix(reminderSlots))
        let spare = limit - events.count - reminders.count
        let more = spare > 0 ? Array(moment.agenda.dropFirst(events.count).prefix(spare)) : []
        VStack(alignment: .leading, spacing: 6) {
            ForEach(events + more) { EventRow(event: $0, now: moment.date, size: size) }
            ForEach(reminders) { ReminderRow(reminder: $0, now: moment.date, size: size) }
            if events.isEmpty && reminders.isEmpty {
                if let next = moment.nextEvent {
                    EventRow(event: next, now: moment.date, size: size)
                } else {
                    Label("All clear today", systemImage: "checkmark.circle")
                        .font(WidgetFonts.title(size))
                        .foregroundStyle(WidgetPalette.secondary)
                }
            }
        }
    }
}

/// A cover with its title under it, opening the item.
struct CoverTile: View {
    let item: WidgetItem
    var caption = true
    var corner: CGFloat = 12

    var body: some View {
        WidgetLink(link: item.link) {
            VStack(alignment: .leading, spacing: 4) {
                CoverArt(item: item, corner: corner)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                if caption {
                    Text(item.title)
                        .font(WidgetFonts.title(10))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
        }
    }
}

struct CoverRow: View {
    let items: [WidgetItem]
    var caption = true

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(items) { CoverTile(item: $0, caption: caption) }
            // keep tiles the same width when there are fewer than four
            ForEach(min(items.count, 4)..<4, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
        }
    }
}

/// Music of the week (or last played): small artworks, title, subtitle.
struct MusicStrip: View {
    let music: WidgetMusic
    var size: CGFloat = 40

    var body: some View {
        WidgetLink(link: music.link) {
            HStack(spacing: 10) {
                ZStack {
                    ForEach(Array(music.items.prefix(3).enumerated().reversed()), id: \.offset) { pair in
                        CoverArt(item: pair.element, corner: 8, showsTitleWhenMissing: false)
                            .frame(width: size, height: size)
                            .offset(x: CGFloat(pair.offset) * 8)
                    }
                }
                .frame(width: size + CGFloat(max(0, min(music.items.count, 3) - 1)) * 8, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    ShelfLabel(text: music.isWeekly ? "Music of the week" : "Last played", symbol: "music.note")
                    Text(music.title).font(WidgetFonts.title(14)).lineLimit(1)
                    Text(music.subtitle).font(WidgetFonts.label(11)).foregroundStyle(WidgetPalette.secondary).lineLimit(1)
                }
                .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
        }
    }
}

/// "12 unread · Netflix Fri · 2 posts"
struct FooterLine: View {
    let moment: WidgetMoment

    var body: some View {
        let parts = Self.parts(moment)
        if !parts.isEmpty {
            HStack(spacing: 10) {
                ForEach(parts, id: \.text) { p in
                    WidgetLink(link: p.link) {
                        Label(p.text, systemImage: p.symbol).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .font(WidgetFonts.label(11))
            .foregroundStyle(WidgetPalette.secondary)
            .widgetAccentable()
        }
    }

    struct Part {
        let text: String
        let symbol: String
        let link: String
    }

    static func parts(_ m: WidgetMoment) -> [Part] {
        var out: [Part] = []
        if m.rssUnread > 0 {
            out.append(Part(text: "\(m.rssUnread) unread", symbol: "dot.radiowaves.up.forward", link: OpenLinkText.section(.rss)))
        }
        if let r = m.renewals.first {
            let more = m.renewals.count > 1 ? " +\(m.renewals.count - 1)" : ""
            out.append(Part(text: "\(r.name) \(WidgetText.renewal(r, now: m.date))\(more)", symbol: "arrow.clockwise",
                            link: r.link))
        }
        if m.socialPending > 0 {
            out.append(Part(text: m.socialPending == 1 ? "1 post" : "\(m.socialPending) posts", symbol: "paperplane",
                            link: OpenLinkText.section(.social)))
        }
        return out
    }
}

// MARK: - Small

/// One hero: the next episode (or today's film, the book, the game) filling the widget, title on top.
struct SmallTodayView: View {
    let moment: WidgetMoment
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        if let hero = moment.hero {
            ZStack(alignment: .bottomLeading) {
                CoverArt(item: hero, corner: 0, showsTitleWhenMissing: false)
                if mode == .fullColor {
                    LinearGradient(colors: [.clear, .black.opacity(0.25), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ShelfLabel(text: Self.label(hero, now: moment.date))
                    Text(hero.title)
                        .font(WidgetFonts.display(18))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                    if !hero.subtitle.isEmpty {
                        Text(hero.kind == .episode ? WidgetText.airs(hero) : hero.subtitle)
                            .font(WidgetFonts.label(11))
                            .foregroundStyle(WidgetPalette.secondary)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                DuePill(moment: moment).padding(8)
            }
            .widgetURL(URL(string: hero.link))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                DayHeader(moment: moment, big: 18)
                AgendaList(moment: moment, limit: 3, size: 12)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
    }

    static func label(_ item: WidgetItem, now: Date) -> String {
        switch item.kind {
        case .episode: return item.airs != nil ? "Tonight" : "Up next"
        case .movie: return "Tonight's pick"
        case .book: return item.progress.map { "Reading · \(Int(($0 * 100).rounded()))%" } ?? "Reading"
        case .game: return "Playing"
        case .track, .playlist: return "Listening"
        }
    }
}

// MARK: - Medium

/// A row of covers: next episode, film, book, game.
struct MediumTodayView: View {
    let moment: WidgetMoment

    var body: some View {
        let row = moment.coverRow(4)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(moment.date.formatted(.dateTime.weekday(.wide).day()))
                    .font(WidgetFonts.display(15))
                    .foregroundStyle(.white)
                    .widgetAccentable()
                if let next = moment.next(calendar: .autoupdatingCurrent), !row.isEmpty {
                    WidgetLink(link: next.link) {
                        Text(WidgetText.next(next, now: moment.date))
                            .font(WidgetFonts.label(11))
                            .foregroundStyle(WidgetPalette.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                DuePill(moment: moment)
            }
            if row.isEmpty {
                AgendaList(moment: moment, limit: 4, size: 13)
                Spacer(minLength: 0)
            } else {
                CoverRow(items: row)
            }
        }
        .padding(12)
    }
}

// MARK: - Large

/// Agenda and reminders, the cover row, music.
struct LargeTodayView: View {
    let moment: WidgetMoment

    var body: some View {
        let row = moment.coverRow(4)
        VStack(alignment: .leading, spacing: 10) {
            DayHeader(moment: moment, big: 22)
            AgendaList(moment: moment, limit: row.isEmpty ? 8 : 4, size: 13)
            if !row.isEmpty {
                Spacer(minLength: 0)
                CoverRow(items: row)
            }
            if let music = moment.music {
                MusicStrip(music: music, size: 36)
            } else {
                FooterLine(moment: moment)
            }
            if row.isEmpty { Spacer(minLength: 0) }
        }
        .padding(14)
    }
}

// MARK: - Extra large portrait (iOS 27, a whole Home Screen page)

/// A magazine page: date and agenda, a big hero backdrop, the Watch / Read / Play / Listen shelves, a footer line.
struct MagazineTodayView: View {
    let moment: WidgetMoment
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DayHeader(moment: moment, big: 28)
            AgendaList(moment: moment, limit: 5, size: 14)
            if let hero = moment.hero { heroCard(hero) }
            shelves
            Spacer(minLength: 0)
            FooterLine(moment: moment)
        }
        .padding(16)
    }

    private func heroCard(_ hero: WidgetItem) -> some View {
        WidgetLink(link: hero.link) {
            ZStack(alignment: .bottomLeading) {
                CoverArt(item: hero, useBackdrop: true, corner: 20, showsTitleWhenMissing: false)
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
                if mode == .fullColor {
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                        .clipShape(.rect(cornerRadius: 20, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    ShelfLabel(text: SmallTodayView.label(hero, now: moment.date))
                    Text(hero.title).font(WidgetFonts.display(24)).lineLimit(1).minimumScaleFactor(0.7)
                    if !hero.subtitle.isEmpty {
                        Text(hero.kind == .episode ? WidgetText.airs(hero) : hero.subtitle)
                            .font(WidgetFonts.label(12))
                            .foregroundStyle(WidgetPalette.secondary)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .padding(14)
            }
        }
    }

    @ViewBuilder private var shelves: some View {
        let watch = Array(([moment.movie].compactMap { $0 } + moment.tv).prefix(4))
        HStack(alignment: .top, spacing: 14) {
            if !watch.isEmpty {
                shelf("Watch", "play.tv") {
                    HStack(spacing: 6) { ForEach(watch.prefix(3)) { CoverTile(item: $0, caption: false, corner: 8) } }
                }
            }
            if !moment.books.isEmpty {
                shelf("Read", "book") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(moment.books.prefix(2)) { b in bookLine(b) }
                    }
                }
            }
        }
        HStack(alignment: .top, spacing: 14) {
            if !moment.games.isEmpty {
                shelf("Play", "gamecontroller") {
                    HStack(spacing: 6) { ForEach(moment.games.prefix(3)) { CoverTile(item: $0, caption: false, corner: 8) } }
                }
            }
            if let music = moment.music {
                shelf("Listen", "music.note") { MusicStrip(music: music, size: 44) }
            }
        }
    }

    private func shelf<Content: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ShelfLabel(text: title, symbol: symbol)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bookLine(_ b: WidgetItem) -> some View {
        WidgetLink(link: b.link) {
            HStack(spacing: 8) {
                CoverArt(item: b, corner: 6, showsTitleWhenMissing: false)
                    .frame(width: 34, height: 51)
                VStack(alignment: .leading, spacing: 3) {
                    Text(b.title).font(WidgetFonts.title(12)).lineLimit(1)
                    Text(b.subtitle).font(WidgetFonts.label(10)).foregroundStyle(WidgetPalette.secondary).lineLimit(1)
                    if let p = b.progress {
                        ProgressView(value: p)
                            .tint(WidgetPalette.warn)
                            .widgetAccentable()
                    }
                }
                .foregroundStyle(.white)
            }
        }
    }
}
