import SwiftUI
import Charts
import NowfrogCore

struct CounterDetailView: View {
    let counterID: UUID
    @Environment(AppEnvironment.self) private var env
    @State private var range = 30
    @State private var editing: CounterEditorTarget?
    @State private var taps = 0

    var body: some View {
        if let c = env.counters.counter(counterID) {
            content(c)
        } else {
            ContentUnavailableView("Counter Deleted", systemImage: "trash")
        }
    }

    private func content(_ c: Counter) -> some View {
        let model = env.counters
        let summary = model.summary(c)
        let color = Color(lifeHex: c.colorHex)
        let series = CounterStats.series(c.events, days: range, now: Date(), calendar: model.calendar)
        let recent = Array(c.events.suffix(60).reversed().enumerated())
        return List {
            Section {
                VStack(spacing: 12) {
                    SymbolBadge(symbol: c.symbol, colorHex: c.colorHex, size: 56)
                    Text("\(summary.today)")
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(summary.today)))
                    Text(c.dailyGoal.map { "today · goal \($0)" } ?? "today")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Button {
                            model.undoLast(c)
                        } label: {
                            Image(systemName: "minus")
                                .font(.title2.weight(.semibold))
                                .frame(width: 64, height: 48)
                        }
                        .buttonStyle(.bordered)
                        .tint(color)
                        .accessibilityLabel("Undo last")
                        Button {
                            model.add(1, to: c)
                            taps += 1
                        } label: {
                            Image(systemName: "plus")
                                .font(.title2.weight(.semibold))
                                .frame(width: 96, height: 48)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(color)
                        .accessibilityLabel("Add one")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .animation(.snappy, value: summary.today)
            }

            Section("Stats") {
                LabeledContent("This week", value: "\(summary.week)")
                LabeledContent("This month", value: "\(summary.month)")
                LabeledContent("All time", value: "\(summary.allTime)")
                LabeledContent("Current streak", value: days(summary.currentStreak))
                LabeledContent("Best streak", value: days(summary.bestStreak))
                if let record = summary.record {
                    LabeledContent("Record day", value: "\(record.total) · \(record.day.formatted(date: .abbreviated, time: .omitted))")
                }
            }

            Section {
                Picker("Range", selection: $range) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }
                .pickerStyle(.segmented)
                Chart {
                    ForEach(series, id: \.day) { point in
                        BarMark(x: .value("Day", point.day, unit: .day), y: .value("Count", point.total))
                            .foregroundStyle(color.gradient)
                    }
                    if let goal = c.dailyGoal {
                        RuleMark(y: .value("Goal", goal))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                }
                .frame(height: 200)
                .padding(.vertical, 8)
            } header: {
                Text("History")
            }

            if !recent.isEmpty {
                Section("Recent") {
                    ForEach(recent, id: \.offset) { item in
                        HStack {
                            Text(item.element.at.lifeLabel(withTime: true, calendar: model.calendar))
                            Spacer()
                            Text(item.element.delta > 0 ? "+\(item.element.delta)" : "\(item.element.delta)")
                                .monospacedDigit()
                                .foregroundStyle(item.element.delta > 0 ? color : Color.red)
                        }
                    }
                }
            }
        }
        .navigationTitle(c.name)
        .sensoryFeedback(.increase, trigger: taps)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { editing = .edit(c) }
            }
        }
        .sheet(item: $editing) { target in
            CounterEditor(target: target)
        }
    }

    private func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }
}
