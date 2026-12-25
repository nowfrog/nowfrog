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
                    // the name wins the room; the subtitle gives way
                    Text(item.title)
                        .font(theme.title(12))
                        .foregroundStyle(theme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)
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
                            .minimumScaleFactor(0.8)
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

/// The approved four-block page, readable at arm's length: the date; up to three agenda rows (15 pt); three big covers
/// side by side (watching, reading, playing; an empty slot closes up), each with its name on up to two lines and one
/// meta line (S·E, progress, platform); one music line; one summary line of counts. Type never shrinks to make room:
/// `WidgetLayout.everything` drops whole blocks (the summary, then the music, then the agenda's third row). No money
/// amounts and no counters here (they have their own widgets).
struct EverythingPageView: View {
    let moment: WidgetMoment
    @Environment(\.widgetTheme) private var theme

    let gap: CGFloat = 12
    let rowGap: CGFloat = 5
    /// Agenda rows, the music line.
    let rowSize: CGFloat = 15
    /// The covers' names: 17.5 pt, never below 14 (0.8).
    let coverTitle: CGFloat = 17.5
    let metaSize: CGFloat = 13
    let summarySize: CGFloat = 14
    let coverGap: CGFloat = 10

    var body: some View {
        MeasuredPage { size in page(size) }
    }

    private func line(_ size: CGFloat, _ role: WidgetTextRole = .title) -> CGFloat {
        CGFloat(WidgetThemes.estimatedLineHeight(size: Double(size), theme.id, role))
    }

    private var slots: [(WidgetLayout.CoverSlot, WidgetItem)] {
        let watch = moment.tv.first ?? moment.movie
        let read = moment.books.first
        let play = moment.games.first
        return WidgetLayout.coverSlots(watch: watch != nil, read: read != nil, play: play != nil).compactMap { slot in
            switch slot {
            case .watch: return watch.map { (slot, $0) }
            case .read: return read.map { (slot, $0) }
            case .play: return play.map { (slot, $0) }
            }
        }
    }

    private func page(_ size: CGSize) -> some View {
        let events = moment.agenda
        let reminders = moment.openReminders
        let tomorrow = moment.tomorrow
        let items = events.count + reminders.count + tomorrow.count
        let header = WidgetMetrics.header(26)
        let rowH = max(21, line(rowSize) + 2)
        let caption = line(coverTitle) * 2 + line(metaSize, .label) + 6
        let shown = slots
        let slotW = CGFloat(WidgetLayout.slotWidth(count: shown.count, width: Double(size.width), gap: Double(coverGap)))
        let summary = WidgetWording.summaryParts(moment)
        // a cover is at most 2:3 of a three-across slot (wider slots crop rather than grow taller)
        let narrow: Double = WidgetLayout.slotWidth(count: 3, width: Double(size.width), gap: Double(coverGap))
        let tallest: Double = (min(Double(slotW), narrow) * 1.5).rounded(.down)
        let covers: (caption: Double, minimum: Double, maximum: Double)? =
            shown.isEmpty ? nil : (caption: Double(caption), minimum: 72.0, maximum: tallest)
        let musicH: Double? = moment.music == nil ? nil : Double(line(rowSize) + 2)
        let summaryH: Double? = summary.isEmpty ? nil : Double(line(summarySize, .label) + 2)
        let plan = WidgetLayout.everything(
            height: Double(size.height), header: Double(header), gap: Double(gap), agendaItems: items,
            rowHeight: Double(rowH), rowGap: Double(rowGap), covers: covers, music: musicH, summary: summaryH)
        let split = WidgetLayout.split(events: events.count, reminders: reminders.count, tomorrow: tomorrow.count,
                                       limit: plan.agendaRows)
        return VStack(alignment: .leading, spacing: gap) {
            // the date (no weather: the snapshot has none), reminders due on the right
            DayHeader(moment: moment, big: 26)
                .frame(height: header, alignment: .topLeading)
            VStack(alignment: .leading, spacing: rowGap) {
                ForEach(Array(events.prefix(split.events))) { e in
                    EventRow(event: e, now: moment.date, size: rowSize, minScale: 1).frame(height: rowH)
                }
                ForEach(Array(reminders.prefix(split.reminders))) { r in
                    ReminderRow(reminder: r, now: moment.date, size: rowSize, minScale: 1).frame(height: rowH)
                }
                ForEach(Array(tomorrow.prefix(split.tomorrow))) { e in
                    EventRow(event: e, now: moment.date, size: rowSize, minScale: 1).frame(height: rowH)
                }
                if items == 0 { AllClearRow(size: rowSize).frame(height: rowH) }
            }
            if plan.coverHeight > 0 {
                HStack(alignment: .top, spacing: coverGap) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { pair in
                        cover(pair.element.1, width: slotW, height: CGFloat(plan.coverHeight), caption: caption)
                    }
                }
            }
            if plan.showsMusic, let m = moment.music {
                WidgetLink(link: m.link) {
                    Text(WidgetWording.musicLine(title: MusicStrip.title(m), artist: MusicStrip.subtitle(m)))
                        .font(theme.title(rowSize))
                        .foregroundStyle(theme.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            if plan.showsSummary {
                // as many counts as fit whole, most useful first
                OneOf((1...summary.count).reversed().map { summary.prefix($0).joined(separator: " · ") }) { text in
                    Text(theme.tagText(text))
                        .font(theme.label(summarySize))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// A big cover, its name under it (two lines, never below 14 pt) and one meta line.
    private func cover(_ item: WidgetItem, width: CGFloat, height: CGFloat, caption: CGFloat) -> some View {
        WidgetLink(link: item.link) {
            VStack(alignment: .leading, spacing: 4) {
                CoverArt(item: item, useBackdrop: width > height, corner: 10)
                    .frame(width: width, height: height)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(theme.title(coverTitle))
                        .foregroundStyle(theme.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .multilineTextAlignment(.leading)
                    Text(theme.tagText(WidgetWording.coverMeta(item)))
                        .font(theme.label(metaSize))
                        .foregroundStyle(theme.meta)
                        .lineLimit(1)
                }
                .frame(width: width, height: caption - 4, alignment: .topLeading)
            }
        }
    }
}
