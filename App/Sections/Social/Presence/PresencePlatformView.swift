import SwiftUI
import Charts
import NowfrogCore

/// One platform: a chart per metric with its 1D / 1W / 1M changes, the profile link and the daily history.
struct PresencePlatformView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openURL) private var openURL
    let platform: PresencePlatform
    @State private var range: PresenceRange = .quarter

    var body: some View {
        let model = env.presence
        let latest = PresenceTrends.latest(model.snapshots, platform)
        List {
            if let latest, latest.reading.status == .unavailable, model.quietLine(platform) == nil {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Unavailable on \(Self.dayLabel(latest.day))")
                            Text(latest.reading.error ?? "No reason given").font(.footnote).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                } footer: {
                    if !platform.isOfficialAPI {
                        Text("\(platform.name) is read from the public profile page, which changes or blocks automated visits now and then. The history keeps the last good numbers.")
                    }
                }
            }
            if model.state(platform) == .waiting {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Waiting for the first snapshot")
                            Text("The server measures every day at \(model.nextRunText). Take Snapshot Now on the Presence screen measures right away.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "clock")
                    }
                }
            }
            if platform.isAcademic {
                Section {
                    NavigationLink(value: PresenceRoute.papers(platform)) {
                        Label {
                            HStack {
                                Text("Papers")
                                Spacer()
                                if let list = model.paperList(platform) {
                                    Text(list.countText).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: "doc.text")
                        }
                    }
                }
            }
            Section {
                Picker("Range", selection: $range) {
                    ForEach(PresenceRange.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            ForEach(platform.metrics) { metric in
                let series = model.series(platform, metric.key)
                if !series.isEmpty {
                    Section(metric.label) {
                        MetricChart(series: series, range: range, tint: platform.tint)
                    }
                }
            }
            if let handle = model.settings.handles[platform], let url = platform.profileURL(handle: handle) {
                Section {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Open \(platform.name) Profile", systemImage: "safari")
                    }
                }
            }
            history
        }
        .navigationTitle(platform.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var history: some View {
        let rows = env.presence.snapshots.reversed().compactMap { s -> (String, PresenceReading)? in
            s.reading(platform).map { (s.date, $0) }
        }.filter { $0.1.status != .skipped }.prefix(60)
        if !rows.isEmpty {
            Section("History") {
                ForEach(Array(rows), id: \.0) { row in
                    let (day, reading) = row
                    HStack {
                        Text(Self.dayLabel(day))
                        Spacer()
                        if let h = reading.headline {
                            Text("\(PresenceFormat.count(h.value)) \(h.metric.label.lowercased())")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Unavailable").foregroundStyle(.orange)
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    static func dayLabel(_ day: String) -> String {
        guard let d = PresenceDay.date(day) else { return day }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "UTC")!))
    }
}

private struct MetricChart: View {
    let series: [PresencePoint]
    let range: PresenceRange
    let tint: Color

    var body: some View {
        let points = PresenceTrends.clip(series, range)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(PresenceFormat.count(series.last?.value ?? 0))
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                Spacer()
                ForEach(PresencePeriod.allCases) { period in
                    if let d = PresenceTrends.delta(series, period) {
                        VStack(spacing: 1) {
                            DeltaChip(value: d)
                            Text(period.label).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if points.count > 1 {
                chart(points)
                    .frame(height: 160)
            } else {
                Text("The chart appears after the second day.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func chart(_ points: [PresencePoint]) -> some View {
        Chart(points) { p in
            AreaMark(x: .value("Day", p.date), y: .value("Value", p.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("Day", p.date), y: .value("Value", p.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
        }
        .chartYScale(domain: .automatic(includesZero: false))
    }
}
