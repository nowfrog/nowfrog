import SwiftUI
import NowfrogCore

enum CounterEditorTarget: Identifiable {
    case new
    case edit(Counter)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let c): return c.id.uuidString
        }
    }
}

/// Big tiles: tap adds one (with a haptic), long press for everything else.
struct CountersView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var editing: CounterEditorTarget?
    @State private var detail: UUID?
    @State private var showArchived = false
    @State private var amountFor: Counter?
    @State private var amountText = ""
    @State private var showAmount = false
    @State private var deleting: Counter?
    @State private var showDelete = false
    @State private var taps = 0

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        @Bindable var model = env.counters
        let visible = model.counters.filter { $0.archived == showArchived }
        ScrollView {
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(showArchived ? "No Archived Counters" : "No Counters", systemImage: "plus.circle")
                } description: {
                    Text(showArchived ? "Archived counters appear here." : "Count anything: coffees, push-ups, pages. Tap a tile to add one.")
                } actions: {
                    if !showArchived {
                        Button("New Counter") { editing = .new }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.top, 60)
            }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(visible) { c in
                    CounterTile(counter: c, today: model.today(c))
                        .onTapGesture {
                            model.add(1, to: c)
                            taps += 1
                        }
                        .contextMenu { menu(c) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(showArchived ? "Archived Counters" : "Counters")
        .sensoryFeedback(.increase, trigger: taps)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle(isOn: $showArchived) {
                        Label("Show Archived", systemImage: "archivebox")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editing = .new
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Counter")
            }
        }
        .sheet(item: $editing) { target in
            CounterEditor(target: target)
        }
        .navigationDestination(item: $detail) { id in
            CounterDetailView(counterID: id)
        }
        .alert("Add an Amount", isPresented: $showAmount) {
            TextField("Amount, e.g. 5 or -2", text: $amountText)
                .keyboardType(.numbersAndPunctuation)
            Button("Add") {
                if let c = amountFor, let value = Int(amountText.trimmingCharacters(in: .whitespaces)), value != 0 {
                    model.add(value, to: c)
                    taps += 1
                }
                amountFor = nil
            }
            Button("Cancel", role: .cancel) { amountFor = nil }
        } message: {
            Text(amountFor?.name ?? "")
        }
        .confirmationDialog("Delete \(deleting?.name ?? "counter")?", isPresented: $showDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let c = deleting { model.delete(c) }
                deleting = nil
            }
        } message: {
            Text("Its file moves to Counters/.trash in the Files app.")
        }
        .alert("Couldn't Save", isPresented: $model.hasError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    @ViewBuilder private func menu(_ c: Counter) -> some View {
        let model = env.counters
        Button {
            model.add(1, to: c)
            taps += 1
        } label: {
            Label("Add One", systemImage: "plus")
        }
        Button {
            model.undoLast(c)
        } label: {
            Label("Undo Last (−1)", systemImage: "minus")
        }
        Button {
            amountText = ""
            amountFor = c
            showAmount = true
        } label: {
            Label("Add Amount…", systemImage: "plusminus")
        }
        Divider()
        Button {
            detail = c.id
        } label: {
            Label("Details & Stats", systemImage: "chart.bar")
        }
        Button {
            editing = .edit(c)
        } label: {
            Label("Edit", systemImage: "pencil")
        }
        Button {
            model.setArchived(c, !c.archived)
        } label: {
            Label(c.archived ? "Unarchive" : "Archive", systemImage: "archivebox")
        }
        Divider()
        Button(role: .destructive) {
            deleting = c
            showDelete = true
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

struct CounterTile: View {
    let counter: Counter
    let today: Int

    var body: some View {
        let color = Color(lifeHex: counter.colorHex)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Image(systemName: counter.symbol)
                    .font(.title2.weight(.semibold))
                Spacer()
                if let goal = counter.dailyGoal {
                    GoalRing(progress: goal > 0 ? Double(today) / Double(goal) : 0)
                        .frame(width: 26, height: 26)
                }
            }
            Spacer(minLength: 8)
            Text("\(today)")
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(today)))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(counter.name)
                .font(.headline)
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .leading)
        .background(
            LinearGradient(colors: [color, color.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: color.opacity(0.25), radius: 10, y: 6)
        .animation(.snappy, value: today)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(counter.name), \(today) today")
        .accessibilityHint("Tap to add one. Touch and hold for more.")
        .accessibilityAddTraits(.isButton)
    }
}

struct GoalRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.3), lineWidth: 4)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if progress >= 1 {
                Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy))
            }
        }
    }
}

struct CounterEditor: View {
    let target: CounterEditorTarget
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var symbol: String
    @State private var colorHex: String
    @State private var hasGoal: Bool
    @State private var goal: Int

    init(target: CounterEditorTarget) {
        self.target = target
        switch target {
        case .new:
            _name = State(initialValue: "")
            _symbol = State(initialValue: Counter.defaultSymbol)
            _colorHex = State(initialValue: Counter.defaultColor)
            _hasGoal = State(initialValue: false)
            _goal = State(initialValue: 1)
        case .edit(let c):
            _name = State(initialValue: c.name)
            _symbol = State(initialValue: c.symbol)
            _colorHex = State(initialValue: c.colorHex)
            _hasGoal = State(initialValue: c.dailyGoal != nil)
            _goal = State(initialValue: c.dailyGoal ?? 1)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        SymbolBadge(symbol: symbol, colorHex: colorHex, size: 72)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    TextField("Name", text: $name)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                }
                Section("Color") {
                    ColorSwatchPicker(selection: $colorHex)
                }
                Section("Icon") {
                    SymbolPicker(symbols: LifePalette.counterSymbols, selection: $symbol, tint: Color(lifeHex: colorHex))
                }
                Section {
                    Toggle("Daily Goal", isOn: $hasGoal)
                    if hasGoal {
                        Stepper("\(goal) a day", value: $goal, in: 1...10_000)
                    }
                } footer: {
                    Text("With a goal, a day counts towards your streak only when you reach it.")
                }
            }
            .navigationTitle(isNew ? "New Counter" : "Edit Counter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Done") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var isNew: Bool {
        if case .new = target { return true }
        return false
    }

    private func save() {
        let model = env.counters
        let goalValue: Int? = hasGoal ? goal : nil
        switch target {
        case .new:
            model.create(name: name, symbol: symbol, colorHex: colorHex, dailyGoal: goalValue)
        case .edit(let c):
            model.edit(c, name: name, symbol: symbol, colorHex: colorHex, dailyGoal: goalValue)
        }
        dismiss()
    }
}
