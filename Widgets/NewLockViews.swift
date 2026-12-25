import SwiftUI
import WidgetKit
import NowfrogCore

/// The Lock Screen gauges: Weeks of life (the year or the life as a ring), Time today (against the daily limit) and
/// Next event (a ring that fills in the two hours before it). Rendered by the system in its own tint; no pictures.
struct NewLockView: View {
    let kind: NewKind
    let entry: NewEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch kind {
            case .lockTime: time
            case .lockEvent: event
            default: life
            }
        }
        .containerBackground(for: .widget) { Color.clear }
    }

    private var cal: Calendar { .autoupdatingCurrent }

    // MARK: Weeks of life

    @ViewBuilder private var life: some View {
        let year = WidgetLife.yearFraction(entry.date, calendar: cal)
        let lifeShare = entry.sidecar.life?.fraction(at: entry.date)
        let week = entry.sidecar.life?.weekIndex(at: entry.date)
        switch family {
        case .accessoryCircular:
            let showLife = entry.ring == .life && lifeShare != nil
            let value = showLife ? (lifeShare ?? 0) : year
            ZStack {
                AccessoryWidgetBackground()
                Gauge(value: value) {
                    Image(systemName: showLife ? "hourglass" : "calendar")
                } currentValueLabel: {
                    VStack(spacing: -2) {
                        Text("\(Int((value * 100).rounded(.down)))%")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                        Text(showLife ? "life" : entry.date.formatted(.dateTime.year()))
                            .font(.system(size: 8, weight: .semibold))
                    }
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
            }
            .accessibilityLabel(showLife ? "\(Int(value * 100)) percent of life" : "\(Int(value * 100)) percent of the year")
        case .accessoryInline:
            if let week, let lifeShare {
                Label("Week \(week.formatted()) · \(Int((lifeShare * 100).rounded(.down)))% of life", systemImage: "hourglass")
            } else {
                Label("\(Int((year * 100).rounded(.down)))% of \(entry.date.formatted(.dateTime.year()))", systemImage: "calendar")
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                if let week, let lifeShare, let total = entry.sidecar.life?.totalWeeks {
                    Text("Week \(week.formatted()) of \(total.formatted())").font(.headline).widgetAccentable()
                    Gauge(value: lifeShare) { Text("Life") }.gaugeStyle(.accessoryLinearCapacity)
                } else {
                    Text("This year").font(.headline).widgetAccentable()
                }
                Text("\(entry.date.formatted(.dateTime.year())) · \(Int((year * 100).rounded(.down)))% gone")
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Time today

    @ViewBuilder private var time: some View {
        let g = entry.gauge
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Gauge(value: g.fraction) {
                    Image(systemName: "gauge.with.needle")
                } currentValueLabel: {
                    Text(WidgetDuration.short(g.used))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.6)
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
            }
            .accessibilityLabel("\(WidgetDuration.short(g.used)) of \(WidgetDuration.short(g.limit)) today")
        case .accessoryInline:
            Label(g.hasLimit ? "\(WidgetDuration.short(g.used)) of \(WidgetDuration.short(g.limit)) today"
                             : "\(WidgetDuration.short(g.used)) today", systemImage: "gauge.with.needle")
        default:
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Image(systemName: "gauge.with.needle")
                    Text("Time today").font(.headline)
                    Spacer(minLength: 0)
                    Text(WidgetDuration.short(g.used)).font(.headline.monospacedDigit())
                }
                .widgetAccentable()
                Gauge(value: g.fraction) { Text("Today") }.gaugeStyle(.accessoryLinearCapacity)
                Text(g.hasLimit ? (g.level == .over ? "Past your \(WidgetDuration.short(g.limit)) limit"
                                                    : "\(WidgetDuration.short(g.remaining)) left of \(WidgetDuration.short(g.limit))")
                                : "No daily limit set")
                    .font(.caption)
                    .lineLimit(1)
            }
        }
    }

    // MARK: Next event

    private var nextEvent: WidgetEvent? {
        entry.moment.nextEvent.flatMap { $0.start > entry.date ? $0 : nil }
    }

    /// 0 two hours or more before the event, 1 at its start.
    private func closeness(_ e: WidgetEvent) -> Double {
        let left = e.start.timeIntervalSince(entry.date)
        return min(1, max(0, 1 - left / 7200))
    }

    @ViewBuilder private var event: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if let e = nextEvent {
                    Gauge(value: closeness(e)) {
                        Image(systemName: "calendar")
                    } currentValueLabel: {
                        VStack(spacing: -1) {
                            Image(systemName: "calendar").font(.system(size: 9, weight: .semibold))
                            Text(WidgetText.time(e.start))
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .minimumScaleFactor(0.6)
                        }
                    }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .widgetAccentable()
                } else {
                    Image(systemName: "calendar.badge.checkmark").font(.system(size: 20, weight: .semibold))
                }
            }
            .widgetURL(nextEvent.flatMap { URL(string: $0.link) })
        case .accessoryInline:
            if let e = nextEvent {
                Label { Text("\(e.title) · \(Text(e.start, style: .relative))") } icon: { Image(systemName: "calendar") }
            } else {
                Label("No more events today", systemImage: "calendar")
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                if let e = nextEvent {
                    Text(e.title).font(.headline).lineLimit(1).widgetAccentable()
                    Text("\(WidgetText.eventTime(e, now: entry.date)) · in \(Text(e.start, style: .relative))")
                        .font(.caption)
                        .lineLimit(1)
                    Gauge(value: closeness(e)) { Text("Soon") }.gaugeStyle(.accessoryLinearCapacity)
                } else {
                    Label("No more events today", systemImage: "calendar").font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(nextEvent.flatMap { URL(string: $0.link) })
        }
    }
}
