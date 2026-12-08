import SwiftUI
import NowfrogCore

/// Six weeks of the month with coloured dots, and the selected day's events and reminders below.
/// Tapping the selected day again opens it in the Day view.
struct CalendarMonthView: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var selected: Date
    let reminders: [Reminder]
    let actions: CalendarActions

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    var body: some View {
        let cal = env.calendar.calendar
        let grid = CalendarQueries.monthGrid(for: selected, calendar: cal)
        let start = grid[0]
        let end = EventDay(grid[41], in: cal).adding(days: 1).start(in: cal)
        let occurrences = env.calendar.occurrences(from: start, to: end)
        let due = CalendarQueries.remindersDue(reminders, from: start, to: end)
        let month = cal.component(.month, from: selected)
        let selectedItems = CalendarQueries.dayItems(on: selected, occurrences: occurrences, reminders: due, calendar: cal)

        VStack(spacing: 0) {
            PeriodHeader(title: selected.formatted(.dateTime.month(.wide).year()),
                         onPrevious: { shift(-1) }, onNext: { shift(1) })
            HStack(spacing: 0) {
                let symbols = weekdaySymbols(cal)
                ForEach(0..<7, id: \.self) { i in
                    Text(symbols[i])
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(grid, id: \.self) { day in
                    let items = CalendarQueries.dayItems(on: day, occurrences: occurrences, reminders: due, calendar: cal)
                    MonthDayCell(day: day,
                                 inMonth: cal.component(.month, from: day) == month,
                                 isToday: cal.isDateInToday(day),
                                 isSelected: cal.isDate(day, inSameDayAs: selected),
                                 colors: items.all.prefix(4).map { actions.color($0) },
                                 count: items.all.count,
                                 calendar: cal)
                        .onTapGesture {
                            if cal.isDate(day, inSameDayAs: selected) {
                                actions.openDay(day)
                            } else {
                                selected = day
                            }
                        }
                }
            }
            .modifier(PeriodSwipe(onPrevious: { shift(-1) }, onNext: { shift(1) }))
            Divider()
            List {
                Section {
                    if selectedItems.isEmpty {
                        Button {
                            actions.newEvent(cal.date(bySettingHour: 9, minute: 0, second: 0, of: selected) ?? selected, false)
                        } label: {
                            Label("No Events · Add One", systemImage: "plus.circle")
                        }
                    }
                    ForEach(selectedItems.all) { entry in
                        CalendarEntryRow(entry: entry, day: selected, actions: actions)
                    }
                } header: {
                    Text(CalendarText.dayTitle(selected, calendar: cal))
                }
            }
            .listStyle(.plain)
        }
    }

    private func shift(_ months: Int) {
        let cal = env.calendar.calendar
        if let moved = cal.date(byAdding: .month, value: months, to: selected) {
            selected = cal.startOfDay(for: moved)
        }
    }

    private func weekdaySymbols(_ cal: Calendar) -> [String] {
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        return (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
    }
}

struct MonthDayCell: View {
    let day: Date
    let inMonth: Bool
    let isToday: Bool
    let isSelected: Bool
    let colors: [Color]
    let count: Int
    let calendar: Calendar

    var body: some View {
        VStack(spacing: 3) {
            Text("\(calendar.component(.day, from: day))")
                .font(.callout.weight(isToday || isSelected ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(numberColor)
                .frame(width: 32, height: 32)
                .background {
                    if isSelected {
                        Circle().fill(isToday ? Color.red : Color.primary)
                    }
                }
            HStack(spacing: 3) {
                ForEach(colors.indices, id: \.self) { i in
                    Circle().fill(colors[i]).frame(width: 5, height: 5)
                }
            }
            .frame(height: 5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .contentShape(Rectangle())
        .opacity(inMonth ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted) + (count > 0 ? ", \(count) items" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var numberColor: Color {
        if isSelected { return isToday ? .white : Color(.systemBackground) }
        if isToday { return .red }
        return .primary
    }
}
