import SwiftUI
import NowfrogCore

/// The Calendar section: month, week, day and list views of nowfrog's own events, with the reminders that have a
/// due date on their day.
struct CalendarView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage("calendar.mode") private var modeRaw = CalendarMode.month.rawValue
    @AppStorage("calendar.showReminders") private var showReminders = true
    @State private var selected = Calendar.autoupdatingCurrent.startOfDay(for: Date())
    @State private var detail: EventOccurrence?
    @State private var pendingDetail: EventOccurrence?
    @State private var editing: EventEditorTarget?
    @State private var editingReminder: Reminder?
    @State private var showCalendars = false
    @State private var showSearch = false
    @State private var scrollTrigger = 0

    var body: some View {
        @Bindable var model = env.calendar
        let mode = CalendarMode(rawValue: modeRaw) ?? .month
        let reminders = showReminders ? env.reminders.reminders : []
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("View", selection: $modeRaw) {
                    ForEach(CalendarMode.allCases) { m in
                        Text(m.title).tag(m.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Button("Today") { goToToday() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            switch mode {
            case .month:
                CalendarMonthView(selected: $selected, reminders: reminders, actions: actions)
            case .week:
                CalendarWeekView(selected: $selected, reminders: reminders, actions: actions, scrollTrigger: scrollTrigger)
            case .day:
                CalendarDayView(selected: $selected, reminders: reminders, actions: actions, scrollTrigger: scrollTrigger)
            case .list:
                CalendarAgendaView(start: selected, reminders: reminders, actions: actions)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("Calendar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("Search Events")
                Button {
                    showCalendars = true
                } label: {
                    Image(systemName: "calendar.badge.checkmark")
                }
                .accessibilityLabel("Calendars")
                Button {
                    newEvent(at: nil, allDay: false)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Event")
            }
        }
        .sheet(item: $detail) { occurrence in
            NavigationStack {
                EventDetailView(occurrence: occurrence)
            }
        }
        .sheet(item: $editing) { target in
            EventEditorSheet(target: target)
        }
        .sheet(item: $editingReminder) { r in
            ReminderDetailSheet(reminder: r, isNew: false)
        }
        .sheet(isPresented: $showCalendars) {
            CalendarListSheet()
        }
        .sheet(isPresented: $showSearch, onDismiss: {
            if let p = pendingDetail {
                pendingDetail = nil
                detail = p
            }
        }) {
            CalendarSearchSheet { occurrence in
                selected = model.calendar.startOfDay(for: occurrence.start)
                pendingDetail = occurrence
            }
        }
        .alert("Couldn't Save", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var actions: CalendarActions {
        CalendarActions(
            open: { detail = $0 },
            openReminder: { editingReminder = $0 },
            toggleReminder: { env.reminders.toggleCompleted($0) },
            newEvent: { date, allDay in newEvent(at: date, allDay: allDay) },
            openDay: { day in
                selected = env.calendar.calendar.startOfDay(for: day)
                modeRaw = CalendarMode.day.rawValue
            },
            color: { entry in
                switch entry {
                case .event(let o): return env.calendar.color(o.event)
                case .reminder(let r): return Color(lifeHex: env.reminders.list(r.listId)?.colorHex ?? ReminderList.defaultColor)
                }
            }
        )
    }

    private func goToToday() {
        selected = env.calendar.calendar.startOfDay(for: Date())
        scrollTrigger += 1
    }

    /// Opens the editor for a new event: at `date`, or the next hour today, or 09:00 on the selected day.
    private func newEvent(at date: Date?, allDay: Bool) {
        let cal = env.calendar.calendar
        let start: Date
        if let date {
            start = date
        } else if cal.isDateInToday(selected) {
            let next = Date().addingTimeInterval(3600)
            start = cal.dateInterval(of: .hour, for: next)?.start ?? next
        } else {
            start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: selected) ?? selected
        }
        Task {
            guard let calendarId = await env.calendar.defaultCalendarID() else { return }
            let time: EventTime = allDay
                ? .allDay(first: EventDay(start, in: cal), last: EventDay(start, in: cal))
                : .timed(start: start, end: start.addingTimeInterval(3600), timeZone: TimeZone.current.identifier)
            editing = EventEditorTarget(draft: CalendarEvent(calendarId: calendarId, title: "", time: time), occurrence: nil)
        }
    }
}
