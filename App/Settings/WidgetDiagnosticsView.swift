import SwiftUI
import UIKit
import WidgetKit
import NowfrogCore

/// Settings › Diagnostics › Widgets: the files the widgets read (when written, how far ahead they reach) and the
/// widgets' own log (`WidgetDiagnostics`: files that would not read, fallbacks, memory warnings). No content.
struct WidgetDiagnosticsView: View {
    @State private var lines: [String] = []
    @State private var snapshot: WidgetSnapshot?
    @State private var sidecar: WidgetSidecar?

    var body: some View {
        List {
            Section {
                LabeledContent("Today snapshot", value: snapshot.map { Self.stamp($0.generatedAt) } ?? "Not written")
                if let s = snapshot {
                    LabeledContent("Covers until", value: Self.stamp(s.coverageEnd(calendar: .autoupdatingCurrent)))
                    LabeledContent("Format", value: "\(s.version)")
                }
                LabeledContent("Sidecar", value: sidecar.map { Self.stamp($0.generatedAt) } ?? "Not written")
                LabeledContent("Background refresh", value: WidgetRefresh.lastRun.map(Self.stamp) ?? "Not yet")
                Button {
                    Task { await WidgetPublisher.shared.refreshNow(); load() }
                } label: {
                    Label("Refresh widgets now", systemImage: "arrow.clockwise")
                }
            } header: {
                Text("Files")
            } footer: {
                Text("The widgets show the week ahead from these files and keep their own copy of the last good ones. The background refresh runs when iOS allows it.")
            }

            Section {
                if lines.isEmpty {
                    Text("Nothing logged.").foregroundStyle(.secondary)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            } header: {
                Text("Log")
            }

            if !lines.isEmpty {
                Section {
                    Button {
                        UIPasteboard.general.string = lines.joined(separator: "\n")
                    } label: {
                        Label("Copy Log", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive) {
                        if let url = WidgetContainer.diagnosticsURL() { try? FileManager.default.removeItem(at: url) }
                        load()
                    } label: {
                        Label("Clear Log", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("Widgets")
        .onAppear(perform: load)
        .refreshable { load() }
    }

    private func load() {
        snapshot = WidgetContainer.readSnapshot()
        sidecar = WidgetContainer.readSidecar()
        let text = WidgetContainer.diagnosticsURL().flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        lines = WidgetDiagnostics.lines(text)
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
