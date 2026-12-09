import SwiftUI
import NowfrogCore

/// Streaks and totals, like Apple Journal's Insights. Computed from the entries in memory, shown only here.
struct JournalInsightsView: View {
    /// The Journal's page switcher, as the list's first row (see `SectionPagePicker`).
    var pagePicker: Binding<JournalMode>?
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.journal
        let i = model.insights
        let year = model.calendar.component(.year, from: Date())
        List {
            if let pagePicker {
                ListPagePickerSection(title: "View", selection: pagePicker)
            }
            Section("Streaks") {
                row("Current streak", days(i.currentStreak), "flame.fill", .orange)
                row("Longest streak", days(i.longestStreak), "trophy.fill", .yellow)
            }
            Section(String(year)) {
                row("Entries", "\(i.entriesThisYear)", "book.fill", .blue)
                row("Days journaled", "\(i.daysThisYear)", "calendar", .green)
                row("Words written", i.wordsThisYear.formatted(), "text.alignleft", .purple)
            }
            Section("All time") {
                row("Entries", "\(i.totalEntries)", "books.vertical.fill", .teal)
                if let avg = i.averageMood {
                    let mood = JournalMood.allCases[min(6, max(0, Int(avg.rounded()) - 1))]
                    row("Average mood", "\(mood.emoji) \(mood.label)", "face.smiling", .pink)
                }
                let places = Set(model.entries.compactMap { $0.location?.name }).count
                if places > 0 { row("Places", "\(places)", "mappin.and.ellipse", .red) }
                let photos = model.entries.reduce(0) { $0 + $1.attachments(.photo).count }
                if photos > 0 { row("Photos", "\(photos)", "photo.fill", .indigo) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }

    private func row(_ title: String, _ value: String, _ symbol: String, _ tint: Color) -> some View {
        HStack {
            Label {
                Text(title)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint)
            }
            Spacer()
            Text(value).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
