import SwiftUI
import NowfrogCore

/// A month at a time: days with entries are marked (darker with more entries); tap a day to list its entries.
struct JournalCalendarView: View {
    let open: (UUID) -> Void
    var onTag: ((String) -> Void)?
    /// The Journal's page switcher, as the list's first row (see `SectionPagePicker`).
    var pagePicker: Binding<JournalMode>?
    @Environment(AppEnvironment.self) private var env
    @State private var month = Date()
    @State private var selected: Date?

    var body: some View {
        let model = env.journal
        let cal = model.calendar
        let counts = JournalQuery.days(model.entries, inMonthOf: month, calendar: cal)
        List {
            if let pagePicker {
                ListPagePickerSection(title: "View", selection: pagePicker)
            }
            Section {
                VStack(spacing: 10) {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("Previous month")
                        Spacer()
                        Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel("Next month")
                    }
                    .buttonStyle(.borderless)
                    grid(counts: counts, cal: cal)
                    Button("Today") {
                        month = Date()
                        selected = cal.startOfDay(for: Date())
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                }
                .padding(.vertical, 6)
            }
            if let day = selected {
                let items = JournalQuery.entries(model.entries, on: day, calendar: cal)
                Section(day.formatted(.dateTime.weekday(.wide).day().month(.wide))) {
                    if items.isEmpty {
                        Text("No entries on this day.").foregroundStyle(.secondary)
                    }
                    ForEach(items) { e in
                        JournalEntryCard(entry: e, onTag: onTag)
                            .onTapGesture { open(e.id) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { open(e.id) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func shift(_ months: Int) {
        month = env.journal.calendar.date(byAdding: .month, value: months, to: month) ?? month
        selected = nil
    }

    private func grid(counts: [Int: Int], cal: Calendar) -> some View {
        let start = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let days = cal.range(of: .day, in: .month, for: start)?.count ?? 30
        // Monday first, as the rest of nowfrog's calendars.
        let lead = (cal.component(.weekday, from: start) + 5) % 7
        let cells: [Int?] = Array(repeating: nil, count: lead) + (1...days).map { Optional($0) }
        let symbols = ["M", "T", "W", "T", "F", "S", "S"]
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)
        let today = cal.startOfDay(for: Date())
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                Text(symbols[i]).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                if let day, let date = cal.date(byAdding: .day, value: day - 1, to: start) {
                    let n = counts[day] ?? 0
                    let isSelected = selected.map { cal.isDate($0, inSameDayAs: date) } ?? false
                    Button { selected = cal.startOfDay(for: date) } label: {
                        Text("\(day)")
                            .font(.callout.weight(cal.isDate(date, inSameDayAs: today) ? .bold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(n > 0 ? Color.white : Color.primary)
                            .background {
                                Circle()
                                    .fill(n > 0 ? Color(hex: 0x3d7bff).opacity(min(1, 0.45 + Double(n) * 0.2)) : Color.clear)
                                    .overlay(Circle().stroke(isSelected ? Color.accentColor : .clear, lineWidth: 2))
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(date.formatted(date: .long, time: .omitted)), \(n) entries")
                } else {
                    Color.clear.frame(height: 36)
                }
            }
        }
    }
}
