import SwiftUI
import NowfrogCore

struct EventEditorTarget: Identifiable {
    let id = UUID()
    /// For an occurrence of a series: the series with that occurrence's dates.
    let draft: CalendarEvent
    /// The occurrence being edited; nil for a new event.
    let occurrence: EventOccurrence?
}

enum EventRepeatChoice: String, CaseIterable, Identifiable {
    case never, daily, weekly, monthly, yearly, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return "Never"
        case .daily: return "Every Day"
        case .weekly: return "Every Week"
        case .monthly: return "Every Month"
        case .yearly: return "Every Year"
        case .custom: return "Custom"
        }
    }
}

enum EventRepeatEnd: String, CaseIterable, Identifiable {
    case never, onDate, afterCount

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return "Never"
        case .onDate: return "On Date"
        case .afterCount: return "After"
        }
    }
}

/// New or edit event: title, place, all-day, start and end, repeat, calendar, alerts, notes. Saving a change to one
/// occurrence of a repeating event asks whether it is for that event only or for the future ones too.
struct EventEditorSheet: View {
    let target: EventEditorTarget
    var onSaved: () -> Void = {}
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var draft: CalendarEvent
    @State private var isAllDay: Bool
    @State private var start: Date
    @State private var end: Date
    @State private var repeatChoice: EventRepeatChoice
    @State private var weekdays: Set<Int>
    @State private var customUnit: RepeatUnit
    @State private var customN: Int
    @State private var repeatEnd: EventRepeatEnd
    @State private var untilDate: Date
    @State private var count: Int
    @State private var alerts: [Int]
    @State private var askScope = false

    init(target: EventEditorTarget, onSaved: @escaping () -> Void = {}) {
        self.target = target
        self.onSaved = onSaved
        let cal = Calendar.autoupdatingCurrent
        let e = target.draft
        _draft = State(initialValue: e)
        switch e.time {
        case .allDay(let first, let last):
            _isAllDay = State(initialValue: true)
            _start = State(initialValue: first.start(in: cal).addingTimeInterval(9 * 3600))
            _end = State(initialValue: last.start(in: cal).addingTimeInterval(10 * 3600))
        case .timed(let s, let en, _):
            _isAllDay = State(initialValue: false)
            _start = State(initialValue: s)
            _end = State(initialValue: en)
        }
        var choice = EventRepeatChoice.never
        var unit = RepeatUnit.week
        var n = 2
        var days: Set<Int> = []
        var endChoice = EventRepeatEnd.never
        var until = cal.date(byAdding: .month, value: 3, to: Date()) ?? Date()
        var times = 10
        if let r = e.recurrence {
            days = Set(r.weekdays)
            unit = r.unit
            n = max(r.interval, 1)
            if r.interval > 1 {
                choice = .custom
            } else {
                switch r.unit {
                case .day: choice = .daily
                case .week: choice = .weekly
                case .month: choice = .monthly
                case .year: choice = .yearly
                }
            }
            if let u = r.until {
                endChoice = .onDate
                until = u.start(in: cal)
            } else if let c = r.count {
                endChoice = .afterCount
                times = c
            }
        }
        _repeatChoice = State(initialValue: choice)
        _weekdays = State(initialValue: days)
        _customUnit = State(initialValue: unit)
        _customN = State(initialValue: n)
        _repeatEnd = State(initialValue: endChoice)
        _untilDate = State(initialValue: until)
        _count = State(initialValue: times)
        _alerts = State(initialValue: e.alerts.map(\.minutesBefore))
    }

    private var isNew: Bool { target.occurrence == nil }

    var body: some View {
        let model = env.calendar
        let cal = model.calendar
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                        .font(.headline)
                    TextField("Location", text: $draft.location)
                }

                Section {
                    Toggle("All-day", isOn: $isAllDay)
                    DatePicker("Starts", selection: $start,
                               displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                    DatePicker("Ends", selection: $end, in: start...,
                               displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                }

                Section {
                    Picker("Repeat", selection: $repeatChoice) {
                        ForEach(EventRepeatChoice.allCases) { c in
                            Text(c.title).tag(c)
                        }
                    }
                    if repeatChoice == .custom {
                        Stepper("Every \(CalendarText.plural(customN, unitName(customUnit)))", value: $customN, in: 1...999)
                        Picker("Unit", selection: $customUnit) {
                            ForEach(RepeatUnit.allCases, id: \.self) { u in
                                Text(unitName(u).capitalized + "s").tag(u)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    if repeatChoice == .weekly || (repeatChoice == .custom && customUnit == .week) {
                        WeekdayPicker(selection: $weekdays, calendar: cal)
                    }
                    if repeatChoice != .never {
                        Picker("End Repeat", selection: $repeatEnd) {
                            ForEach(EventRepeatEnd.allCases) { c in
                                Text(c.title).tag(c)
                            }
                        }
                        switch repeatEnd {
                        case .never:
                            EmptyView()
                        case .onDate:
                            DatePicker("End Date", selection: $untilDate, in: start..., displayedComponents: .date)
                        case .afterCount:
                            Stepper(CalendarText.plural(count, "time"), value: $count, in: 1...999)
                        }
                    }
                } footer: {
                    if let rule = buildRule(cal) {
                        Text(CalendarText.repeatText(rule, calendar: cal))
                    }
                }

                Section {
                    Picker("Calendar", selection: $draft.calendarId) {
                        ForEach(model.calendars) { c in
                            Label {
                                Text(c.name)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(lifeHex: c.colorHex))
                            }
                            .tag(c.id)
                        }
                    }
                }

                Section {
                    ForEach(alerts, id: \.self) { minutes in
                        HStack {
                            Label(CalendarText.alert(minutes, allDay: isAllDay), systemImage: "bell")
                            Spacer()
                            Button {
                                alerts.removeAll { $0 == minutes }
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove alert")
                        }
                    }
                    let presets = (isAllDay ? CalendarText.allDayAlerts : CalendarText.timedAlerts).filter { !alerts.contains($0) }
                    if !presets.isEmpty {
                        Menu {
                            ForEach(presets, id: \.self) { minutes in
                                Button(CalendarText.alert(minutes, allDay: isAllDay)) {
                                    alerts.append(minutes)
                                    alerts.sort(by: >)
                                }
                            }
                        } label: {
                            Label("Add Alert", systemImage: "bell.badge")
                        }
                    }
                } header: {
                    Text("Alerts")
                }

                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...10)
                }
            }
            .navigationTitle(isNew ? "New Event" : "Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: start) { old, new in
                // Moving the start keeps the duration, as in Apple Calendar.
                end = end.addingTimeInterval(new.timeIntervalSince(old))
            }
            .onChange(of: isAllDay) { _, allDay in
                // Alerts mean different things for all-day and timed events: keep the ones that still apply.
                let valid = allDay ? CalendarText.allDayAlerts : CalendarText.timedAlerts
                alerts = alerts.filter { valid.contains($0) }
                if !allDay, end <= start { end = start.addingTimeInterval(3600) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Done") { save() }
                }
            }
            .confirmationDialog("This is a repeating event.", isPresented: $askScope, titleVisibility: .visible) {
                if let occurrence = target.occurrence {
                    Button("Save for This Event Only") {
                        env.calendar.updateOccurrence(buildEvent(), day: occurrence.day, scope: .thisEvent)
                        finish()
                    }
                    Button("Save for Future Events") {
                        env.calendar.updateOccurrence(buildEvent(), day: occurrence.day, scope: .futureEvents)
                        finish()
                    }
                    Button("Save for All Events") {
                        env.calendar.updateOccurrence(buildEvent(), day: occurrence.day, scope: .allEvents)
                        finish()
                    }
                }
            }
        }
    }

    private func unitName(_ unit: RepeatUnit) -> String {
        switch unit {
        case .day: return "day"
        case .week: return "week"
        case .month: return "month"
        case .year: return "year"
        }
    }

    private func buildRule(_ cal: Calendar) -> EventRecurrence? {
        let startWeekday = cal.component(.weekday, from: start)
        var rule: EventRecurrence
        switch repeatChoice {
        case .never: return nil
        case .daily: rule = EventRecurrence(unit: .day)
        case .weekly: rule = EventRecurrence(unit: .week, weekdays: weekdays.union([startWeekday]).sorted())
        case .monthly: rule = EventRecurrence(unit: .month)
        case .yearly: rule = EventRecurrence(unit: .year)
        case .custom:
            rule = EventRecurrence(unit: customUnit, interval: customN,
                                   weekdays: customUnit == .week ? weekdays.union([startWeekday]).sorted() : [])
        }
        switch repeatEnd {
        case .never: break
        case .onDate: rule.until = EventDay(untilDate, in: cal)
        case .afterCount: rule.count = count
        }
        return rule
    }

    private func buildEvent() -> CalendarEvent {
        let cal = env.calendar.calendar
        var e = draft
        if isAllDay {
            let first = EventDay(start, in: cal)
            e.time = .allDay(first: first, last: max(first, EventDay(end, in: cal)))
        } else {
            var zone = TimeZone.current.identifier
            if case .timed(_, _, let z) = target.draft.time { zone = z }
            e.time = .timed(start: start, end: max(start, end), timeZone: zone)
        }
        e.recurrence = buildRule(cal)
        e.alerts = alerts.map { EventAlert(minutesBefore: $0) }
        return e
    }

    private func save() {
        guard let occurrence = target.occurrence else {
            env.calendar.add(buildEvent())
            finish()
            return
        }
        if occurrence.event.recurrence != nil {
            askScope = true
        } else {
            env.calendar.update(buildEvent())
            finish()
        }
    }

    private func finish() {
        onSaved()
        dismiss()
    }
}
