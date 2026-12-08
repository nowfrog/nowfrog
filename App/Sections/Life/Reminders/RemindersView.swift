import SwiftUI
import NowfrogCore

extension SmartList {
    var symbol: String {
        switch self {
        case .today: return "calendar"
        case .scheduled: return "calendar.badge.clock"
        case .all: return "tray.fill"
        case .flagged: return "flag.fill"
        case .completed: return "checkmark"
        }
    }

    var colorHex: String {
        switch self {
        case .today: return "#3D7BFF"
        case .scheduled: return "#FF453A"
        case .all: return "#5B5B60"
        case .flagged: return "#FF9F0A"
        case .completed: return "#8E8E93"
        }
    }
}

extension ReminderPriority {
    var title: String {
        switch self {
        case .none: return "None"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    var marks: String {
        switch self {
        case .none: return ""
        case .low: return "!"
        case .medium: return "!!"
        case .high: return "!!!"
        }
    }
}

/// Home of Reminders, as in Apple Reminders: smart-list cards with counts, then the user's coloured lists.
struct RemindersView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var openSmart: SmartList?
    @State private var listEditor: ListEditorTarget?
    @State private var newReminder: Reminder?
    @State private var deletingList: ReminderList?
    @State private var showDeleteList = false
    @State private var editMode: EditMode = .inactive

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        @Bindable var model = env.reminders
        let counts = model.counts()
        List {
            Section {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(SmartList.allCases, id: \.self) { kind in
                        Button {
                            openSmart = kind
                        } label: {
                            SmartListCard(kind: kind, count: counts[kind] ?? 0)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section {
                if model.lists.isEmpty {
                    Button {
                        listEditor = .new
                    } label: {
                        Label("Add a List", systemImage: "plus.circle.fill")
                    }
                }
                ForEach(model.lists) { list in
                    NavigationLink {
                        ReminderListView(source: .list(list.id))
                    } label: {
                        HStack(spacing: 12) {
                            SymbolBadge(symbol: list.symbol, colorHex: list.colorHex, size: 30)
                            Text(list.name)
                            Spacer()
                            Text("\(model.openCount(inList: list.id))")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            deletingList = list
                            showDeleteList = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            listEditor = .edit(list)
                        } label: {
                            Label("Info", systemImage: "info.circle")
                        }
                        .tint(.gray)
                    }
                    .contextMenu {
                        Button {
                            listEditor = .edit(list)
                        } label: {
                            Label("Show List Info", systemImage: "info.circle")
                        }
                        Button(role: .destructive) {
                            deletingList = list
                            showDeleteList = true
                        } label: {
                            Label("Delete List", systemImage: "trash")
                        }
                    }
                }
                .onMove { source, destination in
                    model.moveLists(from: source, to: destination)
                }
            } header: {
                Text("My Lists")
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, $editMode)
        .navigationTitle("Reminders")
        .navigationDestination(item: $openSmart) { kind in
            ReminderListView(source: .smart(kind))
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if editMode == .active {
                    Button("Done") { editMode = .inactive }
                } else {
                    Menu {
                        Button {
                            Task { await startNewReminder() }
                        } label: {
                            Label("New Reminder", systemImage: "plus.circle")
                        }
                        Button {
                            listEditor = .new
                        } label: {
                            Label("Add List", systemImage: "list.bullet")
                        }
                        Button {
                            editMode = .active
                        } label: {
                            Label("Edit Lists", systemImage: "arrow.up.arrow.down")
                        }
                        .disabled(model.lists.count < 2)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add")
                }
            }
        }
        .sheet(item: $listEditor) { target in
            ListEditor(target: target)
        }
        .sheet(item: $newReminder) { draft in
            ReminderDetailSheet(reminder: draft, isNew: true)
        }
        .confirmationDialog("Delete \(deletingList?.name ?? "list")?", isPresented: $showDeleteList, titleVisibility: .visible) {
            Button("Delete List", role: .destructive) {
                if let list = deletingList { model.deleteList(list) }
                deletingList = nil
            }
        } message: {
            Text("The list and all its reminders move to Reminders/.trash in the Files app.")
        }
        .alert("Couldn't Save", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func startNewReminder() async {
        guard let listId = await env.reminders.defaultListID() else { return }
        newReminder = Reminder(listId: listId, title: "", createdAt: Date())
    }
}

struct SmartListCard: View {
    let kind: SmartList
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                SymbolBadge(symbol: kind.symbol, colorHex: kind.colorHex, size: 34)
                Spacer()
                Text("\(count)")
                    .font(.title.bold())
                    .monospacedDigit()
            }
            Text(kind.title)
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// One list or smart list: rows with a completion circle, swipe actions, and a quick-add row at the bottom.
struct ReminderListView: View {
    let source: ReminderSource
    @Environment(AppEnvironment.self) private var env
    @State private var quickTitle = ""
    @FocusState private var quickFocused: Bool
    @State private var editing: Reminder?
    @State private var showCompleted = false
    @State private var listEditor: ListEditorTarget?

    var body: some View {
        let model = env.reminders
        List {
            switch source {
            case .smart(.scheduled):
                ForEach(model.scheduledDays(), id: \.day) { day in
                    Section {
                        ForEach(day.reminders) { r in row(r, showList: true) }
                    } header: {
                        Text(day.day.lifeLabel(withTime: false, calendar: model.calendar))
                    }
                }
                Section { quickAddRow }
            case .smart(let kind):
                Section {
                    ForEach(model.items(kind)) { r in row(r, showList: true) }
                    if kind != .completed { quickAddRow }
                }
            case .list(let id):
                Section {
                    let items = model.items(inList: id, showCompleted: showCompleted)
                    ForEach(items) { r in row(r, showList: false) }
                        .onMove { from, to in model.move(in: id, visible: items, from: from, to: to) }
                    quickAddRow
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(title)
        .toolbar {
            if case .list(let id) = source, let list = model.list(id) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Toggle(isOn: $showCompleted) {
                            Label("Show Completed", systemImage: "checkmark.circle")
                        }
                        Button {
                            listEditor = .edit(list)
                        } label: {
                            Label("Show List Info", systemImage: "info.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("More")
                }
            }
        }
        .sheet(item: $editing) { r in
            ReminderDetailSheet(reminder: r, isNew: false)
        }
        .sheet(item: $listEditor) { target in
            ListEditor(target: target)
        }
    }

    private var title: String {
        switch source {
        case .smart(let kind): return kind.title
        case .list(let id): return env.reminders.list(id)?.name ?? "List"
        }
    }

    private var tint: Color {
        switch source {
        case .smart(let kind): return Color(lifeHex: kind.colorHex)
        case .list(let id): return Color(lifeHex: env.reminders.list(id)?.colorHex ?? ReminderList.defaultColor)
        }
    }

    private func row(_ r: Reminder, showList: Bool) -> some View {
        let model = env.reminders
        return ReminderRow(reminder: r, list: model.list(r.listId), showList: showList, overdue: model.isOverdue(r),
                           calendar: model.calendar) {
            model.toggleCompleted(r)
        }
        .contentShape(Rectangle())
        .onTapGesture { editing = r }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                model.toggleCompleted(r)
            } label: {
                Label(r.isCompleted ? "Not Done" : "Done", systemImage: "checkmark")
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                model.delete(r)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                model.toggleFlag(r)
            } label: {
                Label(r.flagged ? "Unflag" : "Flag", systemImage: r.flagged ? "flag.slash" : "flag")
            }
            .tint(.orange)
        }
    }

    private var quickAddRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus.circle.fill")
                .font(.title2)
                .foregroundStyle(tint)
            TextField("New Reminder", text: $quickTitle)
                .focused($quickFocused)
                .submitLabel(.next)
                .onSubmit {
                    env.reminders.quickAdd(quickTitle, source: source)
                    quickTitle = ""
                    quickFocused = true
                }
        }
    }
}

struct ReminderRow: View {
    let reminder: Reminder
    let list: ReminderList?
    let showList: Bool
    let overdue: Bool
    let calendar: Calendar
    let onToggle: () -> Void

    var body: some View {
        let color = Color(lifeHex: list?.colorHex ?? ReminderList.defaultColor)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button(action: onToggle) {
                Image(systemName: reminder.isCompleted ? "largecircle.fill.circle" : "circle")
                    .font(.title2)
                    .foregroundStyle(reminder.isCompleted ? color : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(reminder.isCompleted ? "Mark as not done" : "Mark as done")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if reminder.priority != .none {
                        Text(reminder.priority.marks)
                            .foregroundStyle(color)
                            .fontWeight(.bold)
                    }
                    Text(reminder.title)
                        .foregroundStyle(reminder.isCompleted ? Color.secondary : Color.primary)
                }
                let notes = reminder.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !notes.isEmpty {
                    Text(notes)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                details
            }
            Spacer(minLength: 0)
            if reminder.flagged {
                Image(systemName: "flag.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Flagged")
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var details: some View {
        let done = reminder.subtasks.filter(\.done).count
        if reminder.due != nil || reminder.recurrence != nil || (showList && list != nil) || !reminder.subtasks.isEmpty || reminder.link != nil {
            HStack(spacing: 6) {
                if let due = reminder.due {
                    Text(due.date.lifeLabel(withTime: due.hasTime, calendar: calendar))
                        .foregroundStyle(overdue ? Color.red : Color.secondary)
                }
                if reminder.recurrence != nil {
                    Image(systemName: "repeat").foregroundStyle(.secondary)
                }
                if showList, let list {
                    Text(list.name).foregroundStyle(.secondary)
                }
                if !reminder.subtasks.isEmpty {
                    Label("\(done)/\(reminder.subtasks.count)", systemImage: "checklist")
                        .foregroundStyle(.secondary)
                }
                if reminder.link != nil {
                    Image(systemName: "link").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
        }
    }
}
