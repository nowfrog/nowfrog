import SwiftUI
import Charts
import NowfrogCore

/// Social → Presence: one card per platform with today's numbers, the change over the chosen period and a sparkline.
struct PresenceView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var showSettings = false

    var body: some View {
        @Bindable var model = env.presence
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.platforms.isEmpty {
                    emptyState
                } else {
                    Picker("Change over", selection: $model.period) {
                        ForEach(PresencePeriod.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ForEach(model.platforms) { platform in
                        NavigationLink(value: PresenceRoute.platform(platform)) {
                            PresenceCard(platform: platform, period: model.period)
                        }
                        .buttonStyle(.plain)
                    }
                    footer
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Presence")
        .refreshable {
            // Its own task: SwiftUI cancels the refresh action when the list redraws, which aborted the request.
            await Task { await model.sync() }.value
        }
        .task { await model.reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await model.takeSnapshotNow() }
                    } label: {
                        Label("Take Snapshot Now", systemImage: "camera.metering.center.weighted")
                    }
                    .disabled(model.isMeasuring)
                    Button {
                        Task { await model.sync() }
                    } label: {
                        Label("Sync", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Button {
                        showSettings = true
                    } label: {
                        Label("Profiles…", systemImage: "person.crop.circle")
                    }
                } label: {
                    if model.isMeasuring || model.isSyncing {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis")
                    }
                }
                .accessibilityLabel("More")
            }
        }
        .navigationDestination(for: PresenceRoute.self) { route in
            switch route {
            case .platform(let p): PresencePlatformView(platform: p)
            }
        }
        .sheet(isPresented: $showSettings) {
            PresenceSettingsSheet()
        }
        .socialBanner($model.banner)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Your Online Presence", systemImage: "person.2.wave.2")
        } description: {
            Text("Add your YouTube, Scopus, LinkedIn, TikTok, Instagram and Google Scholar profiles. The nowfrog server takes a snapshot every morning and the trends build up here.")
        } actions: {
            Button("Add Profiles") { showSettings = true }
                .buttonStyle(.borderedProminent)
        }
        .padding(.top, 60)
    }

    @ViewBuilder private var footer: some View {
        let model = env.presence
        VStack(alignment: .leading, spacing: 4) {
            if let last = model.lastSnapshot {
                Text("Last snapshot \(last.takenAt.formatted(date: .abbreviated, time: .shortened))")
            }
            if let problem = model.syncProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.top, 4)
    }
}

enum PresenceRoute: Hashable {
    case platform(PresencePlatform)
}

/// A platform's card: headline number, change, other numbers, status and a sparkline.
struct PresenceCard: View {
    @Environment(AppEnvironment.self) private var env
    let platform: PresencePlatform
    let period: PresencePeriod

    var body: some View {
        let model = env.presence
        let latest = PresenceTrends.latest(model.snapshots, platform)
        let good = PresenceTrends.latestGood(model.snapshots, platform)
        VStack(alignment: .leading, spacing: 10) {
            header(latest: latest)
            if let good, let headline = good.reading.headline {
                headlineRow(headline: headline, day: good.day)
                secondary(good.reading, skip: headline.metric.key)
            } else {
                Text(model.settings.handles[platform] == nil ? "No profile set" : "No numbers yet")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(.rect)
    }

    private func header(latest: (day: String, reading: PresenceReading)?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: platform.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(platform.tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(platform.name).font(.headline)
            Spacer(minLength: 0)
            if let latest, latest.reading.status == .unavailable {
                Label("Unavailable", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Unavailable: \(latest.reading.error ?? "")")
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    private func headlineRow(headline: (metric: PresencePlatform.Metric, value: Double), day: String) -> some View {
        let series = env.presence.series(platform, headline.metric.key)
        let delta = PresenceTrends.delta(series, period)
        return HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(PresenceFormat.count(headline.value))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                HStack(spacing: 6) {
                    Text(headline.metric.label).foregroundStyle(.secondary)
                    if let delta { DeltaChip(value: delta) }
                }
                .font(.subheadline)
            }
            Spacer(minLength: 12)
            if series.count > 1 {
                Sparkline(points: PresenceTrends.clip(series, .month), tint: platform.tint)
                    .frame(width: 110, height: 44)
            }
        }
    }

    private func secondary(_ reading: PresenceReading, skip: String) -> some View {
        let others = platform.metrics.filter { $0.key != skip && reading.metrics[$0.key] != nil }.prefix(3)
        return HStack(spacing: 16) {
            ForEach(Array(others)) { m in
                VStack(alignment: .leading, spacing: 1) {
                    Text(PresenceFormat.count(reading.metrics[m.key] ?? 0)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Text(m.label).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct DeltaChip: View {
    let value: Double

    var body: some View {
        let color: Color = value > 0 ? .green : value < 0 ? .red : .secondary
        Text(PresenceFormat.delta(value))
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct Sparkline: View {
    let points: [PresencePoint]
    let tint: Color

    var body: some View {
        Chart(points) { p in
            LineMark(x: .value("Day", p.date), y: .value("Value", p.value))
                .interpolationMethod(.monotone)
                .foregroundStyle(tint)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .accessibilityHidden(true)
    }
}
