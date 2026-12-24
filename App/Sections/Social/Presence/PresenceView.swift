import SwiftUI
import Charts
import NowfrogCore

/// Social → Presence: one card per platform with today's numbers, the change over the chosen period and a sparkline.
struct PresenceView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var showSettings = false
    @State private var showReorder = false
    @State private var signingInToLinkedIn = false
    @State private var query = ""

    var body: some View {
        @Bindable var model = env.presence
        let shown = model.platforms.filter { searchMatches($0.name, query) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // The page's field (its own, or the Social group's: `sectionSearchable`), first row of the content.
                PageSearchField()
                if model.platforms.isEmpty {
                    emptyState
                } else {
                    Picker("Change over", selection: $model.period) {
                        ForEach(PresencePeriod.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ForEach(shown) { platform in
                        let signIn = platform == .linkedin ? model.linkedinSignInTitle : nil
                        // Academic cards open the papers overview (trends are one tap further).
                        NavigationLink(value: platform.isAcademic ? PresenceRoute.papers(platform) : PresenceRoute.platform(platform)) {
                            PresenceCard(platform: platform, period: model.period, reservesButtonRow: signIn != nil)
                        }
                        .buttonStyle(.plain)
                        // Over the card, not inside the link: the button gets its own taps.
                        .overlay(alignment: .bottomLeading) {
                            if let signIn {
                                Button(signIn) { signingInToLinkedIn = true }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .tint(platform.tint)
                                    .padding(16)
                            }
                        }
                    }
                    if shown.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                    footer
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(model.platforms.isEmpty ? .basedOnSize : .automatic)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Presence")
        .sectionSearchable($query, prompt: "Search platforms")
        .refreshable {
            // Its own task: SwiftUI cancels the refresh action when the list redraws, which aborted the request.
            await Task { await model.sync(userInitiated: true) }.value
        }
        .task { await model.opened() }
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
                        Task { await model.sync(userInitiated: true) }
                    } label: {
                        Label("Sync", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    Button {
                        showReorder = true
                    } label: {
                        Label("Reorder Cards…", systemImage: "arrow.up.arrow.down")
                    }
                    .disabled(model.platforms.count < 2)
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
            case .papers(let p): PresencePapersView(platform: p)
            }
        }
        .sheet(isPresented: $showSettings) {
            PresenceSettingsSheet()
        }
        .sheet(isPresented: $showReorder) {
            PresenceReorderSheet()
        }
        .sheet(isPresented: $signingInToLinkedIn) {
            WebLoginSheet(site: .linkedin) {
                signingInToLinkedIn = false
                Task { await model.linkedinSignInFinished() }
            }
        }
        .socialBanner($model.banner)
    }

    private var emptyState: some View {
        let model = env.presence
        return VStack(spacing: 8) {
            ContentUnavailableView {
                Label("No Profiles Yet", systemImage: "person.2.wave.2")
            } description: {
                Text("Nothing is measured until you add your profiles. Tap Add Profiles, enter your YouTube, Scopus, LinkedIn, TikTok, Instagram or Google Scholar handle and Save: the first numbers arrive within a minute, then the nowfrog server takes a snapshot every day at \(model.nextRunText) and the trends build up here.")
            } actions: {
                Button("Add Profiles") { showSettings = true }
                    .buttonStyle(.borderedProminent)
            }
            if let problem = model.syncProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.top, 60)
    }

    @ViewBuilder private var footer: some View {
        let model = env.presence
        VStack(alignment: .leading, spacing: 4) {
            if let last = model.lastSnapshot {
                Text("Last snapshot \(last.takenAt.formatted(date: .abbreviated, time: .shortened)) · next at \(model.nextRunText)")
            } else {
                Text("No snapshot yet · the server measures every day at \(model.nextRunText), or use Take Snapshot Now in the ••• menu")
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
    case papers(PresencePlatform)
}

/// A platform's card: headline number, change, other numbers, status and a sparkline.
struct PresenceCard: View {
    @Environment(AppEnvironment.self) private var env
    let platform: PresencePlatform
    let period: PresencePeriod
    /// Leaves room at the bottom for a button laid over the card (LinkedIn's Sign In).
    var reservesButtonRow = false

    var body: some View {
        let model = env.presence
        let state = model.state(platform)
        let good = PresenceTrends.latestGood(model.snapshots, platform)
        let quiet = model.quietLine(platform)
        VStack(alignment: .leading, spacing: 10) {
            header(state: state, quiet: quiet)
            if let good, let headline = good.reading.headline {
                headlineRow(headline: headline, day: good.day)
                secondary(good.reading, skip: headline.metric.key)
            }
            PresenceStatusLine(state: state, handle: model.settings.handles[platform], nextRun: model.nextRunText, quiet: quiet,
                               quietSymbol: model.quietSymbol(platform))
            if reservesButtonRow { Color.clear.frame(height: 30) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(.rect)
    }

    private func header(state: PresenceCardState, quiet: String?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: platform.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(platform.tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(platform.name).font(.headline)
            Spacer(minLength: 0)
            if case .measured(_, let problem?) = state, quiet == nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Last try failed: \(problem)")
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

/// Under the numbers (or instead of them): the profile, and why there are no fresh numbers.
struct PresenceStatusLine: View {
    let state: PresenceCardState
    let handle: String?
    let nextRun: String
    /// Replaces an expected refusal (Scopus off the university network) with a calm note.
    var quiet: String? = nil
    var quietSymbol = "building.columns"

    var body: some View {
        if let quiet, state != .waiting {
            Label(quiet, systemImage: quietSymbol)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        } else {
            stateLine
        }
    }

    @ViewBuilder private var stateLine: some View {
        switch state {
        case .hidden:
            EmptyView()
        case .waiting:
            VStack(alignment: .leading, spacing: 3) {
                Label("Waiting for the first snapshot", systemImage: "clock")
                    .font(.subheadline.weight(.semibold))
                Text(handleText + "Measured at \(nextRun), or now with Take Snapshot Now.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .unavailable(let day, let reason):
            VStack(alignment: .leading, spacing: 3) {
                Label("Unavailable · \(PresencePlatformView.dayLabel(day))", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(handleText + reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        case .measured(_, let problem):
            if let problem {
                Text("Last try failed: \(problem)")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
        }
    }

    private var handleText: String {
        guard let handle, !handle.isEmpty else { return "" }
        return "\(handle) · "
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

/// Drag the Presence cards into the order you want; saved on this phone when you tap Done.
struct PresenceReorderSheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var order: [PresencePlatform] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(order) { platform in
                    Label {
                        Text(platform.name)
                    } icon: {
                        Image(systemName: platform.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(platform.tint.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
                .onMove { order.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder Cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        env.presence.setCardOrder(order)
                        dismiss()
                    }
                }
            }
        }
        .onAppear { order = env.presence.platforms }
    }
}
