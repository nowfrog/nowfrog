import SwiftUI
import NowfrogCore

enum CalendarEditorTarget: Identifiable {
    case new
    case edit(EventCalendar)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let c): return c.id.uuidString
        }
    }
}

/// The calendars: show or hide each, add, rename, recolour, reorder, delete; and whether reminders show.
struct CalendarListSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @AppStorage("calendar.showReminders") private var showReminders = true
    @State private var editor: CalendarEditorTarget?
    @State private var deleting: EventCalendar?
    @State private var showDelete = false

    var body: some View {
        let model = env.calendar
        let allHidden = !model.calendars.isEmpty && model.calendars.allSatisfy(\.isHidden)
        NavigationStack {
            List {
                Section {
                    ForEach(model.calendars) { c in
                        HStack(spacing: 12) {
                            Button {
                                model.setHidden(c, !c.isHidden)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: c.isHidden ? "circle" : "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Color(lifeHex: c.colorHex))
                                    Text(c.name).foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(c.name)
                            .accessibilityValue(c.isHidden ? "Hidden" : "Shown")
                            Button {
                                editor = .edit(c)
                            } label: {
                                Image(systemName: "info.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Edit \(c.name)")
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleting = c
                                showDelete = true
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        model.moveCalendars(from: source, to: destination)
                    }
                    Button {
                        editor = .new
                    } label: {
                        Label("Add Calendar", systemImage: "plus.circle.fill")
                    }
                } header: {
                    Text("nowfrog")
                } footer: {
                    Text("Hidden calendars keep their alerts. Events are files in Calendar in the Files app.")
                }

                Section {
                    Toggle(isOn: $showReminders) {
                        Label("Reminders", systemImage: "checklist")
                    }
                } footer: {
                    Text("Reminders with a due date appear on their day, with a checkbox.")
                }
            }
            .navigationTitle("Calendars")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(allHidden ? "Show All" : "Hide All") { model.setAllHidden(!allHidden) }
                        .disabled(model.calendars.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $editor) { target in
                CalendarEditor(target: target)
            }
            .confirmationDialog("Delete \(deleting?.name ?? "calendar")?", isPresented: $showDelete, titleVisibility: .visible) {
                Button("Delete Calendar", role: .destructive) {
                    if let c = deleting { model.deleteCalendar(c) }
                    deleting = nil
                }
            } message: {
                Text("The calendar and all its events move to Calendar/.trash in the Files app.")
            }
        }
    }
}

/// Name and colour of a calendar.
struct CalendarEditor: View {
    let target: CalendarEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var colorHex: String

    init(target: CalendarEditorTarget) {
        self.target = target
        switch target {
        case .new:
            _name = State(initialValue: "")
            _colorHex = State(initialValue: EventCalendar.defaultColor)
        case .edit(let c):
            _name = State(initialValue: c.name)
            _colorHex = State(initialValue: c.colorHex)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Circle().fill(Color(lifeHex: colorHex)).frame(width: 14, height: 14)
                        TextField("Calendar Name", text: $name)
                            .font(.headline)
                    }
                }
                Section("Colour") {
                    ColorSwatchPicker(selection: $colorHex)
                }
            }
            .navigationTitle(isNew ? "Add Calendar" : "Edit Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private func save() {
        switch target {
        case .new:
            env.calendar.createCalendar(name: name, colorHex: colorHex)
        case .edit(var c):
            c.name = name
            c.colorHex = colorHex
            env.calendar.updateCalendar(c)
        }
        dismiss()
    }
}
