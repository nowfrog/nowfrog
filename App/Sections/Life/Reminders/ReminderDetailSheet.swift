import SwiftUI
import NowfrogCore

/// The repeat options offered in the sheet; `custom` is "every N days/weeks/months/years".
enum RepeatChoice: String, CaseIterable, Identifiable {
    case never, daily, weekdays, weekly, monthly, yearly, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return "Never"
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .yearly: return "Yearly"
        case .custom: return "Custom"
        }
    }
}

/// Edit everything about a reminder, as in Apple Reminders' details sheet.
struct ReminderDetailSheet: View {
    let isNew: Bool
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Reminder
    @State private var hasDate: Bool
    @State private var hasTime: Bool
    @State private var date: Date
    @State private var repeatChoice: RepeatChoice
    @State private var weekdays: Set<Int>
    @State private var customUnit: RepeatUnit
    @State private var customN: Int
    @State private var hasEnd: Bool
    @State private var endDate: Date
    @State private var linkText: String
    @State private var newSubtask = ""

    private static let workdays: Set<Int> = [2, 3, 4, 5, 6]

    init(reminder: Reminder, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: reminder)
        _hasDate = State(initialValue: reminder.due != nil)
        _hasTime = State(initialValue: reminder.due?.hasTime ?? false)
        let calendar = Calendar.autoupdatingCurrent
        let nextHour = calendar.date(bySetting: .minute, value: 0, of: Date().addingTimeInterval(3600)) ?? Date()
        _date = State(initialValue: reminder.due?.date ?? nextHour)
        _linkText = State(initialValue: reminder.link ?? "")
        let rule = reminder.recurrence
        _hasEnd = State(initialValue: rule?.end != nil)
        _endDate = State(initialValue: rule?.end ?? calendar.date(byAdding: .month, value: 1, to: Date()) ?? Date())
        var choice = RepeatChoice.never
        var days: Set<Int> = []
        var unit = RepeatUnit.week
        var n = 2
        switch rule?.frequency {
        case .none: choice = .never
        case .daily?: choice = .daily
        case .weekly(let w)?:
            days = Set(w)
            choice = days == Self.workdays ? .weekdays : .weekly
        case .monthly?: choice = .monthly
        case .yearly?: choice = .yearly
        case .everyN(let u, let k)?:
            choice = .custom
            unit = u
            n = k
        }
        _repeatChoice = State(initialValue: choice)
        _weekdays = State(initialValue: days)
        _customUnit = State(initialValue: unit)
        _customN = State(initialValue: max(n, 1))
    }

    var body: some View {
        let model = env.reminders
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                        .font(.headline)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(1...6)
                    TextField("Link (nowfrog://…)", text: $linkText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Toggle(isOn: $hasDate) {
                        Label("Date", systemImage: "calendar").labelStyle(TintedIconLabelStyle(color: .red))
                    }
                    if hasDate {
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                    }
                    Toggle(isOn: $hasTime) {
                        Label("Time", systemImage: "clock.fill").labelStyle(TintedIconLabelStyle(color: .blue))
                    }
                    if hasTime {
                        DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                    }
                }

                if hasDate {
                    Section {
                        Picker(selection: $repeatChoice) {
                            ForEach(RepeatChoice.allCases) { choice in
                                Text(choice.title).tag(choice)
                            }
                        } label: {
                            Label("Repeat", systemImage: "repeat").labelStyle(TintedIconLabelStyle(color: .gray))
                        }
                        if repeatChoice == .weekly {
                            WeekdayPicker(selection: $weekdays, calendar: model.calendar)
                        }
                        if repeatChoice == .custom {
                            Stepper("Every \(customN) \(unitName(customUnit, customN))", value: $customN, in: 1...999)
                            Picker("Unit", selection: $customUnit) {
                                ForEach(RepeatUnit.allCases, id: \.self) { u in
                                    Text(unitName(u, 2).capitalized).tag(u)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        if repeatChoice != .never {
                            Toggle("End Repeat", isOn: $hasEnd)
                            if hasEnd {
                                DatePicker("End Date", selection: $endDate, in: date..., displayedComponents: .date)
                            }
                        }
                    }
                }

                Section {
                    Toggle(isOn: $draft.flagged) {
                        Label("Flag", systemImage: "flag.fill").labelStyle(TintedIconLabelStyle(color: .orange))
                    }
                    Picker(selection: $draft.priority) {
                        ForEach(ReminderPriority.allCases, id: \.self) { p in
                            Text(p.title).tag(p)
                        }
                    } label: {
                        Label("Priority", systemImage: "exclamationmark").labelStyle(TintedIconLabelStyle(color: .red))
                    }
                    Picker(selection: $draft.listId) {
                        ForEach(model.lists) { list in
                            Text(list.name).tag(list.id)
                        }
                    } label: {
                        Label("List", systemImage: "list.bullet").labelStyle(TintedIconLabelStyle(color: .blue))
                    }
                }

                Section("Subtasks") {
                    ForEach($draft.subtasks) { $subtask in
                        HStack(spacing: 12) {
                            Button {
                                subtask.done.toggle()
                            } label: {
                                Image(systemName: subtask.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(subtask.done ? Color.accentColor : Color.secondary)
                            }
                            .buttonStyle(.plain)
                            TextField("Subtask", text: $subtask.title)
                                .strikethrough(subtask.done)
                        }
                    }
                    .onDelete { offsets in draft.subtasks.remove(atOffsets: offsets) }
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                        TextField("Add Subtask", text: $newSubtask)
                            .submitLabel(.next)
                            .onSubmit(addSubtask)
                    }
                }

                if !isNew {
                    Section {
                        Button("Delete Reminder", role: .destructive) {
                            model.delete(draft)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "New Reminder" : "Details")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: hasTime) { _, on in
                if on { hasDate = true }
            }
            .onChange(of: hasDate) { _, on in
                if !on { hasTime = false }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Done") { save() }
                        .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func unitName(_ unit: RepeatUnit, _ n: Int) -> String {
        let singular: String
        switch unit {
        case .day: singular = "day"
        case .week: singular = "week"
        case .month: singular = "month"
        case .year: singular = "year"
        }
        return n == 1 ? singular : singular + "s"
    }

    private func addSubtask() {
        let title = newSubtask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        draft.subtasks.append(Subtask(title: title))
        newSubtask = ""
    }

    private func save() {
        let calendar = env.reminders.calendar
        addSubtask()
        var r = draft
        let link = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        r.link = link.isEmpty ? nil : link
        if hasDate {
            r.due = DueDate(date: hasTime ? date : calendar.startOfDay(for: date), hasTime: hasTime)
            let frequency: RepeatFrequency?
            switch repeatChoice {
            case .never: frequency = nil
            case .daily: frequency = .daily
            case .weekdays: frequency = .weekly(weekdays: Self.workdays.sorted())
            case .weekly:
                let days = weekdays.isEmpty ? [calendar.component(.weekday, from: date)] : weekdays.sorted()
                frequency = .weekly(weekdays: days)
            case .monthly: frequency = .monthly(day: calendar.component(.day, from: date))
            case .yearly: frequency = .yearly
            case .custom: frequency = .everyN(unit: customUnit, n: customN)
            }
            if let frequency {
                // The store moves the anchor when the date or the rule changes.
                r.recurrence = RepeatRule(frequency: frequency, end: hasEnd ? endDate : nil, anchor: draft.recurrence?.anchor)
            } else {
                r.recurrence = nil
            }
        } else {
            r.due = nil
            r.recurrence = nil
        }
        env.reminders.save(r, isNew: isNew)
        dismiss()
    }
}

/// Toggle-able weekday chips (1 = Sunday … 7 = Saturday), in the calendar's week order.
struct WeekdayPicker: View {
    @Binding var selection: Set<Int>
    let calendar: Calendar

    var body: some View {
        let symbols = calendar.veryShortWeekdaySymbols
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        HStack(spacing: 6) {
            ForEach(order, id: \.self) { day in
                let on = selection.contains(day)
                Button {
                    if on { selection.remove(day) } else { selection.insert(day) }
                } label: {
                    Text(symbols[day - 1])
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? Color.accentColor : Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.weekdaySymbols[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

/// Settings-style label: white symbol on a small coloured rounded square.
struct TintedIconLabelStyle: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            configuration.title
        }
    }
}
