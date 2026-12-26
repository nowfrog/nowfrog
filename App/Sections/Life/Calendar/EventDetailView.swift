import SwiftUI
import NowfrogCore

/// An event's details, as in Apple Calendar: when, repeat, calendar, alerts, notes; Edit and Delete.
struct EventDetailView: View {
    let occurrence: EventOccurrence
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var editing: EventEditorTarget?
    @State private var askDelete = false
    @State private var closeAfterEdit = false

    var body: some View {
        let model = env.calendar
        let cal = model.calendar
        // The latest version of the event (it may have been edited since the sheet opened).
        let current = model.event(occurrence.event.id)
            .flatMap { EventExpansion.occurrence(of: $0, on: occurrence.day, calendar: cal) } ?? occurrence
        let event = current.event
        let eventCalendar = model.eventCalendar(event.calendarId)
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(event.title)
                        .font(.title2.bold())
                    if !event.location.isEmpty {
                        Label(event.location, systemImage: "mappin.and.ellipse")
                            .foregroundStyle(.secondary)
                    }
                    Text(CalendarText.when(current, calendar: cal))
                        .padding(.top, 4)
                    if let rule = event.recurrence {
                        Label(CalendarText.repeatText(rule, calendar: cal), systemImage: "repeat")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if event.seriesId != nil {
                        Label("Changed on its own from a repeating event", systemImage: "repeat")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if case .timed(_, _, let zone) = event.time, zone != cal.timeZone.identifier {
                        Label("Time zone: \(zone)", systemImage: "globe")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                HStack {
                    Text("Calendar")
                    Spacer()
                    Circle()
                        .fill(Color(lifeHex: eventCalendar?.colorHex ?? EventCalendar.defaultColor))
                        .frame(width: 10, height: 10)
                    Text(eventCalendar?.name ?? "—").foregroundStyle(.secondary)
                }
                ForEach(event.alerts, id: \.self) { alert in
                    HStack {
                        Text("Alert")
                        Spacer()
                        Text(CalendarText.alert(alert.minutesBefore, allDay: event.isAllDay)).foregroundStyle(.secondary)
                    }
                }
            }

            if !event.notes.isEmpty {
                Section("Notes") {
                    Text(event.notes)
                        .textSelection(.enabled)
                }
            }

            Section {
                Button("Delete Event", role: .destructive) { askDelete = true }
                    .frame(maxWidth: .infinity)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Event Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { startEditing(current) }
            }
        }
        .sheet(item: $editing, onDismiss: {
            if closeAfterEdit { dismiss() }
        }) { target in
            EventEditorSheet(target: target) { closeAfterEdit = true }
        }
        .confirmationDialog(current.isRecurring ? "This is a repeating event." : "Delete this event?",
                            isPresented: $askDelete, titleVisibility: .visible) {
            if current.isRecurring {
                Button("Delete This Event Only", role: .destructive) {
                    model.deleteOccurrence(current, scope: .thisEvent)
                    dismiss()
                }
                Button("Delete All Future Events", role: .destructive) {
                    model.deleteOccurrence(current, scope: .futureEvents)
                    dismiss()
                }
                Button("Delete All Events", role: .destructive) {
                    model.deleteOccurrence(current, scope: .allEvents)
                    dismiss()
                }
            } else {
                Button("Delete Event", role: .destructive) {
                    model.delete(event)
                    dismiss()
                }
            }
        }
        .onChange(of: model.event(occurrence.event.id) == nil) { _, gone in
            if gone && editing == nil { dismiss() }
        }
    }

    /// The editor shows the series with this occurrence's dates.
    private func startEditing(_ current: EventOccurrence) {
        var draft = current.event
        switch draft.time {
        case .timed(_, _, let zone):
            draft.time = .timed(start: current.start, end: current.end, timeZone: zone)
        case .allDay:
            draft.time = .allDay(first: current.firstDay, last: current.lastDay)
        }
        editing = EventEditorTarget(draft: draft, occurrence: current)
    }
}
