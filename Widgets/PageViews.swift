import SwiftUI
import WidgetKit
import NowfrogCore

// The two extra-large portrait pages (iOS 27, 4×6).
// - Focus: the agenda and the reminders fill the page (about 14 rows, check boxes included); Up Next is one small
//   strip at the bottom, or a single line, and never taller than the list (`WidgetLayout.focus`); a small footer.
// - Everything: a dense dashboard, one compact block per section that has something (`WidgetLayout.dashboard`
//   drops the lowest-priority blocks first when the page is full).

// MARK: - Focus

struct FocusPageView: View {
    let moment: WidgetMoment
    @Environment(\.widgetTheme) private var theme

    let gap: CGFloat = 10
    let rowH: CGFloat = 19
    let rowGap: CGFloat = 5

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private func page(_ size: CGSize) -> some View {
        let events = moment.agenda
        let reminders = moment.openReminders
        let tomorrow = moment.tomorrow
        let items = events.count + reminders.count + tomorrow.count
        let header = WidgetMetrics.header(26)
        let up = moment.hero
        let hasFooter = !FooterLine.parts(moment).isEmpty
        let plan = WidgetLayout.focus(height: Double(size.height), header: Double(header), gap: Double(gap),
                                      agenda: .init(items: items, cap: 14, rowHeight: Double(rowH), rowGap: Double(rowGap)),
                                      upNext: up == nil ? nil : (strip: 44, line: 16),
                                      footer: hasFooter ? Double(WidgetMetrics.footer) : nil)
        let split = WidgetLayout.split(events: events.count, reminders: reminders.count, tomorrow: tomorrow.count,
                                       limit: plan.agendaRows)
        return VStack(alignment: .leading, spacing: gap) {
            DayHeader(moment: moment, big: 26)
                .frame(height: header, alignment: .topLeading)
            VStack(alignment: .leading, spacing: rowGap) {
                ForEach(Array(events.prefix(split.events))) { e in
                    EventRow(event: e, now: moment.date, size: 13).frame(height: rowH)
                }
                ForEach(Array(reminders.prefix(split.reminders))) { r in
                    ReminderRow(reminder: r, now: moment.date, size: 13).frame(height: rowH)
                }
                ForEach(Array(tomorrow.prefix(split.tomorrow))) { e in
                    EventRow(event: e, now: moment.date, size: 13).frame(height: rowH)
                }
                if items == 0 {
                    if let next = moment.nextEvent {
                        EventRow(event: next, now: moment.date, size: 13).frame(height: rowH)
                    } else {
                        AllClearRow().frame(height: rowH)
                    }
                }
            }
            Spacer(minLength: 0)
            if plan.upNextHeight > 0, let up {
                UpNextStrip(item: up, now: moment.date, compact: plan.upNextHeight < 30)
                    .frame(height: CGFloat(plan.upNextHeight))
            }
            if plan.showsFooter {
                FooterLine(moment: moment)
                    .frame(height: WidgetMetrics.footer)
            }
        }
    }
}

/// Up Next, kept small: a strip with a tiny cover, or a single line.
struct UpNextStrip: View {
    let item: WidgetItem
    let now: Date
    let compact: Bool
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        WidgetLink(link: item.link) {
            if compact {
                HStack(spacing: 6) {
                    Text(theme.kicker("Up next"))
                        .font(theme.caps(9))
                        .foregroundStyle(theme.label)
                        .fixedSize()
                    Text(item.title)
                        .font(theme.title(12))
                        .foregroundStyle(theme.primary)
                        .lineLimit(1)
                    Text(WidgetText.subtitle(item, now: now))
                        .font(theme.label(11))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    if !theme.textOnly {
                        CoverArt(item: item, corner: 5, showsTitleWhenMissing: false)
                            .frame(width: 28, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        ShelfLabel(text: "Up next · " + SmallTodayView.label(item, now: now))
                        Text(item.title)
                            .font(theme.title(13))
                            .foregroundStyle(theme.primary)
                            .lineLimit(1)
                        HeroSubtitle(item: item, now: now, size: 11)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                .background {
                    if theme.traits.pill == .outlined || theme.traits.pill == .solid {
                        Rectangle().strokeBorder(theme.accent.opacity(0.45), lineWidth: 1)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.chip.opacity(0.6))
                    }
                }
            }
        }
        .clipped()
    }
}

// MARK: - Everything

struct EverythingPageView: View {
    let moment: WidgetMoment
    @Environment(\.widgetTheme) private var theme

    let gap: CGFloat = 8
    let rowH: CGFloat = 18
    let rowGap: CGFloat = 3
    let headerH: CGFloat = 28

    /// Block heights: the label line, then one cover (36), one or two text lines, or the counters' values.
    enum H {
        static let media: CGFloat = 54
        static let oneLine: CGFloat = 32
        static let twoLines: CGFloat = 48
        static let counters: CGFloat = 48
    }

    enum ID: String {
        case watch, read, play, listen, counters, renewals, rss, notes, memos, social, shop, presence, activity
    }

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private var watchItems: [WidgetItem] { moment.tv + [moment.movie].compactMap { $0 } }

    /// Every section with something to show, in page order, with its height and how long it stays when space is short.
    func blocks() -> [WidgetLayout.Block] {
        var out: [WidgetLayout.Block] = []
        func add(_ id: ID, _ h: CGFloat, _ priority: Int, half: Bool = true) {
            out.append(WidgetLayout.Block(id: id.rawValue, height: Double(h), priority: priority, halfWidth: half))
        }
        if !watchItems.isEmpty { add(.watch, H.media, 90) }
        if !moment.books.isEmpty { add(.read, H.media, 85) }
        if !moment.games.isEmpty { add(.play, H.media, 80) }
        if moment.music != nil { add(.listen, H.media, 75) }
        if !moment.counters.isEmpty { add(.counters, H.counters, 70, half: false) }
        if moment.rssUnread > 0 || !moment.rssHeadlines.isEmpty {
            add(.rss, moment.rssHeadlines.count > 1 ? H.twoLines : H.oneLine, 60)
        }
        if !moment.renewals.isEmpty { add(.renewals, moment.renewals.count > 1 ? H.twoLines : H.oneLine, 65) }
        if !moment.notes.isEmpty { add(.notes, moment.notes.count > 1 ? H.twoLines : H.oneLine, 55) }
        if moment.memos != nil { add(.memos, H.oneLine, 45) }
        if moment.socialQueued > 0 || moment.socialPending > 0 { add(.social, H.oneLine, 50) }
        if let shop = moment.shop, !shop.isEmpty { add(.shop, H.oneLine, 40) }
        if !moment.presence.isEmpty { add(.presence, H.oneLine, 35) }
        if let a = moment.activity, a.today > 0 || a.yesterday > 0 { add(.activity, H.oneLine, 30) }
        return out
    }

    private func page(_ size: CGSize) -> some View {
        let events = moment.agenda
        let reminders = moment.openReminders
        let tomorrow = moment.tomorrow
        let items = events.count + reminders.count + tomorrow.count
        let all = blocks()
        let heights = Dictionary(all.map { ($0.id, CGFloat($0.height)) }, uniquingKeysWith: { a, _ in a })
        let plan = WidgetLayout.dashboard(height: Double(size.height), header: Double(headerH), gap: Double(gap),
                                          agenda: .init(items: items, cap: 5, rowHeight: Double(rowH), rowGap: Double(rowGap)),
                                          blocks: all, footer: nil)
        let split = WidgetLayout.split(events: events.count, reminders: reminders.count, tomorrow: tomorrow.count,
                                       limit: plan.agendaRows)
        let column = ((size.width - gap) / 2).rounded(.down)
        return VStack(alignment: .leading, spacing: gap) {
            header
                .frame(height: headerH)
            VStack(alignment: .leading, spacing: rowGap) {
                ForEach(Array(events.prefix(split.events))) { e in
                    EventRow(event: e, now: moment.date, size: 12).frame(height: rowH)
                }
                ForEach(Array(reminders.prefix(split.reminders))) { r in
                    ReminderRow(reminder: r, now: moment.date, size: 12).frame(height: rowH)
                }
                ForEach(Array(tomorrow.prefix(split.tomorrow))) { e in
                    EventRow(event: e, now: moment.date, size: 12).frame(height: rowH)
                }
                if items == 0 { AllClearRow(size: 12).frame(height: rowH) }
            }
            ForEach(Array(plan.rows.enumerated()), id: \.offset) { pair in
                let ids = pair.element
                let rowHeight = ids.compactMap { heights[$0] }.max() ?? 0
                HStack(alignment: .top, spacing: gap) {
                    ForEach(ids, id: \.self) { id in
                        let half = ids.count == 2 || all.first(where: { $0.id == id })?.halfWidth == true
                        block(id)
                            .frame(width: half ? column : size.width, height: heights[id] ?? 0, alignment: .topLeading)
                            .clipped()
                    }
                }
                .frame(height: rowHeight, alignment: .topLeading)
            }
            Spacer(minLength: 0)
        }
    }

    /// "24.12 THURSDAY" (Cyberpunk) / "Thursday 24 December", and how many reminders are due.
    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            DisplayText(theme.isScreen ? WidgetText.numericDate(moment.date) : moment.date.formatted(.dateTime.weekday(.wide)),
                        size: 22)
                .fixedSize()
            Text(theme.isScreen ? moment.date.formatted(.dateTime.weekday(.wide)).uppercased()
                               : moment.date.formatted(.dateTime.day().month(.wide)))
                .font(theme.isScreen ? theme.caps(10) : theme.label(12))
                .tracking(theme.isScreen ? theme.tracking(1.1) : 0)
                .foregroundStyle(theme.meta)
                .lineLimit(1)
            CursorMark(size: 12)
            Spacer(minLength: 4)
            DuePill(moment: moment)
        }
    }

    // MARK: Blocks

    @ViewBuilder private func block(_ raw: String) -> some View {
        switch ID(rawValue: raw) {
        case .watch?: watch
        case .read?: read
        case .play?: play
        case .listen?: listen
        case .counters?: counters
        case .renewals?: renewals
        case .rss?: rss
        case .notes?: notes
        case .memos?: memos
        case .social?: social
        case .shop?: shop
        case .presence?: presence
        case .activity?: activity
        case nil: EmptyView()
        }
    }

    @ViewBuilder private var watch: some View {
        if let first = watchItems.first {
            let more = watchItems.dropFirst().first
            BlockFrame(title: "Watch", symbol: "play.tv", link: first.link) {
                MediaLine(item: first, title: first.title, lines: [WidgetText.subtitle(first, now: moment.date),
                                                                  more.map { $0.kind == .movie ? "+ movie: \($0.title)" : "+ \($0.title)" }])
            }
        }
    }

    @ViewBuilder private var read: some View {
        if let b = moment.books.first {
            BlockFrame(title: "Read", symbol: "book", link: b.link,
                       trailing: b.progress.map { "\(Int(($0 * 100).rounded()))%" }) {
                MediaLine(item: b, title: b.title, lines: [b.subtitle], progress: b.progress)
            }
        }
    }

    @ViewBuilder private var play: some View {
        if let g = moment.games.first {
            BlockFrame(title: "Play", symbol: "gamecontroller", link: g.link,
                       trailing: moment.games.count > 1 ? "+\(moment.games.count - 1)" : nil) {
                MediaLine(item: g, title: g.title, lines: [g.subtitle])
            }
        }
    }

    @ViewBuilder private var listen: some View {
        if let m = moment.music, let art = m.items.first {
            BlockFrame(title: m.isWeekly ? "This week" : "Last played", symbol: "music.note", link: m.link) {
                MediaLine(item: art, title: MusicStrip.title(m), lines: [MusicStrip.subtitle(m)], square: true)
            }
        }
    }

    private var counters: some View {
        BlockFrame(title: "Counters", symbol: "plusminus", link: OpenLinkText.section(.counters)) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(moment.counters.prefix(4).enumerated()), id: \.offset) { pair in
                    let c = pair.element
                    WidgetLink(link: c.link) {
                        VStack(alignment: .leading, spacing: 0) {
                            DisplayText("\(c.today)", size: 18,
                                        color: theme.cycle(pair.offset, own: theme.posterLayout ? nil : WidgetPalette.hex(c.colorHex)))
                            Text(theme.isCyber || theme.id == .terminal ? c.name.lowercased() : theme.titleText(c.name))
                                .font(theme.caps(8.5))
                                .foregroundStyle(theme.label)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var renewals: some View {
        BlockFrame(title: "Renewals", symbol: "arrow.clockwise", link: OpenLinkText.section(.subscriptions)) {
            TextLines(lines: moment.renewals.prefix(2).map { "\($0.name) · \(WidgetText.renewal($0, now: moment.date))" })
        }
    }

    private var rss: some View {
        BlockFrame(title: "RSS", symbol: "dot.radiowaves.up.forward", link: OpenLinkText.section(.rss),
                   trailing: moment.rssUnread > 0 ? "\(moment.rssUnread) unread" : nil) {
            if moment.rssHeadlines.isEmpty {
                TextLines(lines: ["\(moment.rssUnread) unread"])
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(moment.rssHeadlines.prefix(2))) { h in
                        WidgetLink(link: h.link) {
                            TextLines(lines: [h.title])
                        }
                    }
                }
            }
        }
    }

    private var notes: some View {
        BlockFrame(title: "Notes", symbol: "pin", link: OpenLinkText.section(.notes)) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(moment.notes.prefix(2))) { n in
                    WidgetLink(link: n.link) { TextLines(lines: [n.title]) }
                }
            }
        }
    }

    @ViewBuilder private var memos: some View {
        if let m = moment.memos {
            BlockFrame(title: "Memos", symbol: "waveform", link: m.link, trailing: "\(m.count)") {
                TextLines(lines: ["\(m.lastTitle) · \(WidgetText.day(m.lastDate, now: moment.date))"])
            }
        }
    }

    private var social: some View {
        let queued = moment.socialQueued
        let line: String
        if let next = moment.socialNext {
            let cal = Calendar.autoupdatingCurrent
            line = "Next " + (cal.isDate(next, inSameDayAs: moment.date) ? WidgetText.time(next)
                                                                         : WidgetText.day(next, now: moment.date) + " " + WidgetText.time(next))
        } else {
            line = moment.socialPending > 0 ? "\(moment.socialPending) to post today" : "Nothing scheduled"
        }
        return BlockFrame(title: "Posts", symbol: "paperplane", link: OpenLinkText.section(.social),
                          trailing: queued > 0 ? "\(queued) queued" : nil) {
            TextLines(lines: [line])
        }
    }

    @ViewBuilder private var shop: some View {
        if let s = moment.shop {
            BlockFrame(title: "Shop", symbol: "bag", link: OpenLinkText.section(.shop), trailing: "7 days") {
                TextLines(lines: ["\(s.listed) listed · \(s.sold) sold"])
            }
        }
    }

    @ViewBuilder private var presence: some View {
        if let p = moment.presence.first {
            let delta = p.delta.map { " " + WidgetText.signed($0) } ?? ""
            BlockFrame(title: "Presence", symbol: "chart.line.uptrend.xyaxis", link: p.link) {
                TextLines(lines: ["\(p.platform) \(WidgetText.compact(p.value)) \(p.label.lowercased())\(delta)"])
            }
        }
    }

    @ViewBuilder private var activity: some View {
        if let a = moment.activity {
            BlockFrame(title: "Activity", symbol: "waveform.path.ecg", link: nil) {
                TextLines(lines: ["Today \(a.today) · Yesterday \(a.yesterday)"])
            }
        }
    }
}

/// A dashboard block: its label line (with a count on the right) and its content, opening its section.
struct BlockFrame<Content: View>: View {
    let title: String
    var symbol: String?
    /// The section it opens; nil opens the app.
    let link: String?
    var trailing: String?
    @ViewBuilder var content: Content

    var body: some View {
        if let link {
            WidgetLink(link: link) { stack }
        } else {
            stack
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 4) {
            KindHeader(title: title, symbol: symbol, trailing: trailing)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A tiny cover (none in Minimal) beside a title and one or two short lines.
struct MediaLine: View {
    let item: WidgetItem
    let title: String
    let lines: [String?]
    var progress: Double?
    var square = false
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            if !theme.textOnly {
                CoverArt(item: item, corner: 4, showsTitleWhenMissing: false)
                    .frame(width: square ? 36 : 24, height: 36)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(theme.title(11.5))
                    .foregroundStyle(theme.primary)
                    .lineLimit(1)
                ForEach(Array(lines.compactMap { $0 }.filter { !$0.isEmpty }.prefix(2).enumerated()), id: \.offset) { pair in
                    Text(pair.element)
                        .font(theme.label(10))
                        .foregroundStyle(pair.offset == 0 && theme.isScreen ? theme.meta.opacity(0.85) : theme.secondary)
                        .lineLimit(1)
                }
                if let progress {
                    ThemedProgress(value: progress, height: 3).padding(.top, 2)
                }
            }
        }
    }
}

/// One or two short lines of text.
struct TextLines: View {
    let lines: [String]
    @Environment(\.widgetTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.prefix(2).enumerated()), id: \.offset) { pair in
                Text(pair.element)
                    .font(theme.title(11))
                    .foregroundStyle(theme.primary)
                    .lineLimit(1)
            }
        }
    }
}
