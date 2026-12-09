import SwiftUI
import UniformTypeIdentifiers
import NowfrogCore

/// Reminder, place and weather for new entries, Apple Journal import, where the files are.
struct JournalSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var settings = JournalSettings()
    @State private var importing = false
    @State private var working = false
    @State private var importResult: String?

    var body: some View {
        let model = env.journal
        NavigationStack {
            Form {
                Section {
                    Toggle("Daily reminder", isOn: $settings.reminderEnabled)
                    if settings.reminderEnabled {
                        DatePicker("Time", selection: reminderTime, displayedComponents: .hourAndMinute)
                    }
                } footer: {
                    Text("The notification only says \"\(JournalReminder.body)\" Nothing from your Journal ever appears in notifications, widgets, Siri, Spotlight, search or Today.")
                }

                Section {
                    Toggle("Add current place", isOn: $settings.addLocation)
                    Toggle("Add weather", isOn: $settings.addWeather)
                        .disabled(!settings.addLocation)
                } header: {
                    Text("New entries")
                } footer: {
                    Text("Weather comes from Open-Meteo: only the rounded coordinates are sent.")
                }

                Section {
                    Button {
                        importing = true
                    } label: {
                        Label(working ? "Importing…" : "Import from Apple Journal", systemImage: "square.and.arrow.down")
                    }
                    .disabled(working)
                    if let importResult {
                        Text(importResult).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Import")
                } footer: {
                    Text("In Apple Journal: Settings › Journal › Export Journal. Unzip the export in Files, then choose its AppleJournalEntries folder. Importing again skips entries already here.")
                }

                Section {
                    LabeledContent("Entries", value: "\(model.entries.count)")
                    if let report = model.loadReport, !report.skipped.isEmpty {
                        ForEach(report.skipped, id: \.name) { s in
                            VStack(alignment: .leading) {
                                Text(s.name).font(.footnote.monospaced())
                                Text(s.reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Files")
                } footer: {
                    Text("Files › On My iPhone › nowfrog › Journal: one Markdown file per entry, photos and recordings in a folder beside it. Protected while the iPhone is locked and included in the nowfrog backup.")
                }
            }
            .navigationTitle("Journal Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if settings != model.settings { model.saveSettings(settings) }
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                working = true
                Task {
                    let report = await model.importAppleJournal(from: url)
                    working = false
                    if let r = report {
                        var parts = ["Imported \(r.imported)"]
                        if r.alreadyThere > 0 { parts.append("\(r.alreadyThere) already here") }
                        if r.refreshed > 0 { parts.append("\(r.refreshed) updated with tags and lists") }
                        if !r.skipped.isEmpty { parts.append("\(r.skipped.count) skipped") }
                        if r.missingMedia > 0 { parts.append("\(r.missingMedia) photos or recordings missing from the export") }
                        importResult = parts.joined(separator: " · ") + "."
                    }
                }
            }
            .onAppear { settings = model.settings }
        }
    }

    private var reminderTime: Binding<Date> {
        Binding {
            Calendar.current.date(from: DateComponents(hour: settings.reminderHour, minute: settings.reminderMinute)) ?? Date()
        } set: { date in
            let p = Calendar.current.dateComponents([.hour, .minute], from: date)
            settings.reminderHour = p.hour ?? 21
            settings.reminderMinute = p.minute ?? 0
        }
    }
}
