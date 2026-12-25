import SwiftUI
import NowfrogCore

/// Seven days side by side on an hour grid.
struct CalendarWeekView: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selected: Date
    let reminders: [Reminder]
    let actions: CalendarActions
    let scrollTrigger: Int

    var body: some View {
        let cal = env.calendar.calendar
        let days = CalendarQueries.week(containing: selected, calendar: cal)
        let end = EventDay(days[6], in: cal).adding(days: 1).start(in: cal)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                PeriodHeader(title: title(days, cal), onPrevious: { shift(-7) }, onNext: { shift(7) })
                HStack(spacing: 0) {
                    // a height, or Color.clear grows as tall as it can and pushes the hour grid down the screen
                    Color.clear.frame(width: CalendarTimeline.gutter, height: 1)
                    ForEach(days, id: \.self) { day in
                        let isToday = cal.isDateInToday(day)
                        VStack(spacing: 2) {
                            Text(day.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("\(cal.component(.day, from: day))")
                                .font(.subheadline.weight(isToday ? .bold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isToday ? Color.white : Color.primary)
                                .frame(width: 28, height: 28)
                                .background { if isToday { Circle().fill(Color.red) } }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { actions.openDay(day) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                    }
                }
                .padding(.bottom, 4)
            }
            .modifier(PeriodSwipe(onPrevious: { shift(-7) }, onNext: { shift(7) }))
            Divider()
            CalendarTimeline(days: days,
                             occurrences: env.calendar.occurrences(from: days[0], to: end),
                             reminders: CalendarQueries.remindersDue(reminders, from: days[0], to: end),
                             actions: actions,
                             scrollTrigger: scrollTrigger)
        }
    }

    private func shift(_ days: Int) {
        let cal = env.calendar.calendar
        selected = EventDay(selected, in: cal).adding(days: days).start(in: cal)
    }

    private func title(_ days: [Date], _ cal: Calendar) -> String {
        let first = days[0], last = days[6]
        if cal.component(.month, from: first) == cal.component(.month, from: last) {
            return first.formatted(.dateTime.month(.wide).year())
        }
        return first.formatted(.dateTime.month(.abbreviated)) + " – " + last.formatted(.dateTime.month(.abbreviated).year())
    }
}

/// One day on an hour grid, with the week's days on top to jump between them.
struct CalendarDayView: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selected: Date
    let reminders: [Reminder]
    let actions: CalendarActions
    let scrollTrigger: Int

    var body: some View {
        let cal = env.calendar.calendar
        let week = CalendarQueries.week(containing: selected, calendar: cal)
        let end = EventDay(selected, in: cal).adding(days: 1).start(in: cal)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(week, id: \.self) { day in
                        let isSelected = cal.isDate(day, inSameDayAs: selected)
                        let isToday = cal.isDateInToday(day)
                        VStack(spacing: 2) {
                            Text(day.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("\(cal.component(.day, from: day))")
                                .font(.subheadline.weight(isSelected || isToday ? .bold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? Color.white : (isToday ? Color.red : Color.primary))
                                .frame(width: 30, height: 30)
                                .background { if isSelected { Circle().fill(isToday ? Color.red : Color.accentColor) } }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { selected = day }
                        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
                    }
                }
                .padding(.horizontal, 8)
                Text(CalendarText.dayTitle(selected, calendar: cal))
                    .font(.subheadline.weight(.semibold))
                    .padding(.vertical, 6)
            }
            .modifier(PeriodSwipe(onPrevious: { shift(-1) }, onNext: { shift(1) }))
            Divider()
            CalendarTimeline(days: [selected],
                             occurrences: env.calendar.occurrences(from: selected, to: end),
                             reminders: CalendarQueries.remindersDue(reminders, from: selected, to: end),
                             actions: actions,
                             scrollTrigger: scrollTrigger)
        }
    }

    private func shift(_ days: Int) {
        let cal = env.calendar.calendar
        selected = EventDay(selected, in: cal).adding(days: days).start(in: cal)
    }
}

/// The hour grid: an all-day strip on top, then 24 hours with the timed items laid out side by side when they
/// overlap. Tapping an empty hour starts a new event there.
struct CalendarTimeline: View {
    static let gutter: CGFloat = 48
    static let hourHeight: CGFloat = 52

    @Environment(AppEnvironment.self) private var env
    let days: [Date]
    let occurrences: [EventOccurrence]
    let reminders: [Reminder]
    let actions: CalendarActions
    let scrollTrigger: Int

    var body: some View {
        let cal = env.calendar.calendar
        let items = days.map { CalendarQueries.dayItems(on: $0, occurrences: occurrences, reminders: reminders, calendar: cal) }
        VStack(spacing: 0) {
            if items.contains(where: { !$0.allDay.isEmpty }) {
                allDayStrip(items)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        hourLines(cal)
                        HStack(spacing: 0) {
                            Color.clear.frame(width: Self.gutter)
                            ForEach(days.indices, id: \.self) { i in
                                TimelineDayColumn(day: days[i], items: items[i], actions: actions)
                                    .frame(maxWidth: .infinity)
                                    .overlay(alignment: .leading) {
                                        Rectangle().fill(Color(.separator)).frame(width: 0.5)
                                    }
                            }
                        }
                        nowLine(cal)
                    }
                    .frame(height: Self.hourHeight * 24)
                    .padding(.vertical, 10)
                }
                .onAppear { proxy.scrollTo(firstHour(items, cal), anchor: .top) }
                .onChange(of: scrollTrigger) {
                    withAnimation { proxy.scrollTo(firstHour(items, cal), anchor: .top) }
                }
                .onChange(of: days) {
                    proxy.scrollTo(firstHour(items, cal), anchor: .top)
                }
            }
        }
    }

    /// The hour to show first: just before now on today, else the first timed item, else 08:00.
    private func firstHour(_ items: [CalendarDayItems], _ cal: Calendar) -> Int {
        if days.contains(where: { cal.isDateInToday($0) }) {
            return max(0, cal.component(.hour, from: Date()) - 1)
        }
        let starts = items.flatMap(\.timed).map { entry -> Int in
            entry.start < items[0].day ? 0 : cal.component(.hour, from: entry.start)
        }
        return max(0, (starts.min() ?? 8) - (starts.isEmpty ? 0 : 1))
    }

    private func hourLines(_ cal: Calendar) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                HStack(alignment: .top, spacing: 4) {
                    Text(hourLabel(hour, cal))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: Self.gutter - 6, alignment: .trailing)
                        .offset(y: -7)
                    Rectangle().fill(Color(.separator)).frame(height: 0.5)
                }
                .frame(height: Self.hourHeight, alignment: .top)
                .id(hour)
            }
        }
    }

    private func hourLabel(_ hour: Int, _ cal: Calendar) -> String {
        let date = cal.date(bySettingHour: hour, minute: 0, second: 0, of: days[0]) ?? days[0]
        return date.formatted(date: .omitted, time: .shortened)
    }

    @ViewBuilder private func nowLine(_ cal: Calendar) -> some View {
        if let index = days.firstIndex(where: { cal.isDateInToday($0) }) {
            SwiftUI.TimelineView(.everyMinute) { context in
                GeometryReader { geo in
                    let c = cal.dateComponents([.hour, .minute], from: context.date)
                    let y = CGFloat((c.hour ?? 0) * 60 + (c.minute ?? 0)) / 60 * Self.hourHeight
                    let width = (geo.size.width - Self.gutter) / CGFloat(days.count)
                    let x = Self.gutter + width * CGFloat(index)
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(Color.red).frame(width: width, height: 1.5).offset(x: x, y: y)
                        Circle().fill(Color.red).frame(width: 8, height: 8).offset(x: x - 4, y: y - 3.25)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func allDayStrip(_ items: [CalendarDayItems]) -> some View {
        let limit = days.count == 1 ? 6 : 2
        return HStack(alignment: .top, spacing: 0) {
            Text("all-day")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: Self.gutter)
                .padding(.top, 3)
            ForEach(items.indices, id: \.self) { i in
                let entries = items[i].allDay
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(entries.prefix(limit)) { entry in
                        AllDayChip(entry: entry, compact: days.count > 1, actions: actions)
                    }
                    if entries.count > limit {
                        Button("+\(entries.count - limit)") { actions.openDay(items[i].day) }
                            .font(.caption2.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 1)
            }
        }
        .padding(.vertical, 4)
    }
}

/// One day's column of timed items.
struct TimelineDayColumn: View {
    @Environment(AppEnvironment.self) private var env
    let day: Date
    let items: CalendarDayItems
    let actions: CalendarActions

    var body: some View {
        let cal = env.calendar.calendar
        let slots = CalendarQueries.layout(items.timed, day: day, calendar: cal)
        let byId = Dictionary(items.timed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let hourHeight = CalendarTimeline.hourHeight
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        let hour = min(23, max(0, Int(location.y / hourHeight)))
                        let start = cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
                        actions.newEvent(start, false)
                    }
                ForEach(slots) { slot in
                    if let entry = byId[slot.id] {
                        let width = geo.size.width / CGFloat(max(slot.columns, 1))
                        let minutes = CGFloat(slot.endMinute - slot.startMinute)
                        TimelineBlock(entry: entry, compact: minutes < 45, actions: actions)
                            .frame(width: max(width - 2, 0), height: max(minutes / 60 * hourHeight - 2, 14))
                            .offset(x: CGFloat(slot.column) * width + 1, y: CGFloat(slot.startMinute) / 60 * hourHeight + 1)
                    }
                }
            }
        }
    }
}

/// An event (tinted block with a bar) or a reminder (outlined, with its checkbox) on the hour grid.
struct TimelineBlock: View {
    let entry: CalendarEntry
    let compact: Bool
    let actions: CalendarActions

    var body: some View {
        let color = actions.color(entry)
        switch entry {
        case .event(let o):
            Button {
                actions.open(o)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(o.event.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(compact ? 1 : 2)
                    if !compact {
                        if !o.event.location.isEmpty {
                            Text(o.event.location).font(.caption2).lineLimit(1)
                        }
                        Text(o.start.formatted(date: .omitted, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.leading, 6)
                .padding(.trailing, 2)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(color.opacity(0.22), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(alignment: .leading) {
                    UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 5, style: .continuous)
                        .fill(color)
                        .frame(width: 3)
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(o.event.title), \(o.start.formatted(date: .omitted, time: .shortened))")
        case .reminder(let r):
            HStack(alignment: .top, spacing: 3) {
                ReminderCheckbox(reminder: r, color: color, size: .caption) { actions.toggleReminder(r) }
                Button {
                    actions.openReminder(r)
                } label: {
                    Text(r.title)
                        .font(.caption.weight(.medium))
                        .strikethrough(r.isCompleted)
                        .foregroundStyle(r.isCompleted ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(.systemBackground).opacity(0.9), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(color, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
    }
}

/// An all-day event (filled) or a reminder without a time (outlined, with its checkbox).
struct AllDayChip: View {
    let entry: CalendarEntry
    let compact: Bool
    let actions: CalendarActions

    var body: some View {
        let color = actions.color(entry)
        switch entry {
        case .event(let o):
            Button {
                actions.open(o)
            } label: {
                Text(o.event.title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(color.opacity(0.3), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)
        case .reminder(let r):
            HStack(spacing: 3) {
                ReminderCheckbox(reminder: r, color: color, size: .caption2) { actions.toggleReminder(r) }
                Button {
                    actions.openReminder(r)
                } label: {
                    Text(r.title)
                        .font(.caption2.weight(.medium))
                        .strikethrough(r.isCompleted)
                        .foregroundStyle(r.isCompleted ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(color, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
    }
}
