import SwiftUI
import NowfrogCore

/// The list view: from the selected day on, only the days that have something.
struct CalendarAgendaView: View {
    @Environment(AppEnvironment.self) private var env
    let start: Date
    let reminders: [Reminder]
    let actions: CalendarActions
    @State private var daysBack = 0
    @State private var daysAhead = 60

    var body: some View {
        let cal = env.calendar.calendar
        let from = EventDay(start, in: cal).adding(days: -daysBack).start(in: cal)
        let total = daysBack + daysAhead
        let to = EventDay(from, in: cal).adding(days: total).start(in: cal)
        let days = CalendarQueries.agenda(occurrences: env.calendar.occurrences(from: from, to: to),
                                          reminders: CalendarQueries.remindersDue(reminders, from: from, to: to),
                                          from: from, days: total, calendar: cal)
        List {
            Section {
                Button {
                    daysBack += 30
                } label: {
                    Label("Show Earlier", systemImage: "chevron.up")
                }
                Button {
                    showAll(cal)
                } label: {
                    Label("Show All", systemImage: "list.bullet")
                }
            }
            ForEach(days, id: \.day) { day in
                Section {
                    ForEach(day.all) { entry in
                        CalendarEntryRow(entry: entry, day: day.day, actions: actions)
                    }
                } header: {
                    Text(CalendarText.dayTitle(day.day, calendar: cal))
                }
            }
            Section {
                Button {
                    daysAhead += 60
                } label: {
                    Label("Show More", systemImage: "chevron.down")
                }
            } footer: {
                Text("Up to \(to.formatted(date: .abbreviated, time: .omitted)).")
            }
        }
        .listStyle(.insetGrouped)
        .scrollBounceBehavior(.basedOnSize)
        .overlay {
            if days.isEmpty {
                ContentUnavailableView("No Events", systemImage: "calendar",
                                       description: Text("Nothing in the next \(daysAhead) days."))
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: start) {
            daysBack = 0
            daysAhead = 60
        }
    }

    /// Every event: from the first one ever to the last one (repeating series: a year past the later of today and
    /// the selected day, since they never end).
    private func showAll(_ cal: Calendar) {
        let events = env.calendar.events
        guard !events.isEmpty else { return }
        func first(_ e: CalendarEvent) -> Date {
            switch e.time {
            case .allDay(let first, _): return first.start(in: cal)
            case .timed(let start, _, _): return start
            }
        }
        let starts = events.map(first)
        let base = EventDay(start, in: cal).start(in: cal)
        let earliest = starts.min() ?? base
        var latest = starts.max() ?? base
        if events.contains(where: { $0.recurrence != nil }) {
            latest = max(latest, cal.date(byAdding: .year, value: 1, to: max(base, Date())) ?? latest)
        }
        let back = cal.dateComponents([.day], from: earliest, to: base).day ?? 0
        let ahead = cal.dateComponents([.day], from: base, to: latest).day ?? 0
        daysBack = max(0, back + 1)
        daysAhead = max(60, ahead + 1)
    }
}

/// Finds events by title, place or notes; upcoming first, then past ones.
struct CalendarSearchSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let onOpen: (EventOccurrence) -> Void

    var body: some View {
        let model = env.calendar
        let results = CalendarQueries.search(query, events: model.events, now: Date(), calendar: model.calendar)
        NavigationStack {
            List {
                PageSearchSection()
                ForEach(results) { result in
                    Button {
                        onOpen(result.occurrence)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(model.color(result.event))
                                .frame(width: 4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(result.event.title).foregroundStyle(.primary)
                                Text(whenText(result.occurrence))
                                    .font(.subheadline)
                                    .foregroundStyle(result.isUpcoming ? Color.secondary : Color.secondary.opacity(0.7))
                                if !result.event.location.isEmpty {
                                    Text(result.event.location)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if result.event.recurrence != nil {
                                Image(systemName: "repeat").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
            .scrollBounceBehavior(.basedOnSize)
            .overlay {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("Search Events", systemImage: "magnifyingglass",
                                           description: Text("Titles, places and notes, in every calendar."))
                        .allowsHitTesting(false) // the field is under it, in the list
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .allowsHitTesting(false)
                }
            }
            .contentSearchable(text: $query, prompt: "Events, places, notes")
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func whenText(_ o: EventOccurrence) -> String {
        if o.isAllDay { return o.start.formatted(date: .abbreviated, time: .omitted) + " · all-day" }
        return o.start.formatted(date: .abbreviated, time: .shortened)
    }
}
