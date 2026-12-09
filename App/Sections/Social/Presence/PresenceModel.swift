import SwiftUI
import NowfrogCore

/// Presence as the screens see it: the snapshots and handles in Documents/Presence, synced with the nowfrog Worker.
@MainActor @Observable
final class PresenceModel {
    private(set) var snapshots: [PresenceSnapshot] = []
    private(set) var settings = PresenceSettings()
    private(set) var isSyncing = false
    private(set) var isMeasuring = false
    private(set) var lastSync: Date?
    /// Why the last sync could not reach the Worker (shown under the cards).
    private(set) var syncProblem: String?
    var period: PresencePeriod = .week
    /// A one-line message for the banner.
    var banner: String?

    @ObservationIgnored let store: PresenceStore
    /// The nowfrog Worker, or nil when not logged in. Set by `AppEnvironment`.
    @ObservationIgnored var api: @MainActor () async -> APIClient? = { nil }
    @ObservationIgnored private var started = false
    /// The handles last measured on purpose in this session, so a failing Worker is not asked again on every sync.
    @ObservationIgnored private var autoMeasured: [PresencePlatform: String]?

    init(store: PresenceStore) {
        self.store = store
    }

    func start() {
        guard !started else { return }
        started = true
        Task { await reload() }
    }

    func reload() async {
        snapshots = await store.snapshots()
        settings = await store.settings()
    }

    /// At most once an hour when the app comes to the foreground.
    func becameActive() {
        if let lastSync, Date().timeIntervalSince(lastSync) < 3600 { return }
        Task { await sync() }
    }

    func sync() async {
        guard !isSyncing else { return }
        guard let api = await api() else {
            syncProblem = "Log in to nowfrog in Settings to collect a snapshot every day."
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let report = try await store.sync(PresenceClient(api: api))
            lastSync = Date()
            syncProblem = nil
            await reload()
            if report.newSnapshots > 0 { banner = report.newSnapshots == 1 ? "1 new snapshot" : "\(report.newSnapshots) new snapshots" }
        } catch is CancellationError {
            // Interrupted, not failed: the next sync picks it up.
            return
        } catch {
            syncProblem = Self.describe(error)
            return
        }
        isSyncing = false
        await measureNewProfiles()
    }

    /// Profiles set after the day's 05:00 UTC run would otherwise wait until tomorrow: measure them now, once.
    private func measureNewProfiles() async {
        let handles = settings.handles
        guard !PresenceTrends.unmeasured(snapshots, handles: handles).isEmpty, autoMeasured != handles else { return }
        autoMeasured = handles
        await takeSnapshotNow()
    }

    func takeSnapshotNow() async {
        guard !isMeasuring else { return }
        guard let api = await api() else {
            banner = "Log in to nowfrog in Settings first."
            return
        }
        isMeasuring = true
        defer { isMeasuring = false }
        do {
            let client = PresenceClient(api: api)
            // Make sure the Worker measures the handles set on this phone.
            try await client.putConfig(settings.handles)
            let snap = try await store.takeSnapshotNow(client)
            await reload()
            let ok = snap.readings.filter { $0.status == .ok }.count
            let tried = snap.readings.filter { $0.status != .skipped }.count
            banner = "Snapshot taken · \(ok) of \(tried) platforms"
        } catch is CancellationError {
        } catch {
            banner = Self.describe(error)
        }
    }

    func save(_ new: PresenceSettings) async {
        let client = await api().map { PresenceClient(api: $0) }
        do {
            let changed = try await store.saveAndPush(new, client: client)
            banner = client == nil ? "Saved on this phone · log in to nowfrog to start the daily snapshots" : "Saved"
            await reload()
            // New or changed profiles are measured right away instead of at the next 05:00 UTC run.
            if changed, client != nil, !settings.handles.isEmpty {
                autoMeasured = settings.handles
                await takeSnapshotNow()
            }
        } catch {
            // The file is saved before the push: the Worker gets the handles on the next sync.
            banner = "Saved on this phone · \(Self.describe(error))"
            await reload()
        }
    }

    // MARK: Reading

    /// Platforms with a handle or with history, in the fixed order.
    var platforms: [PresencePlatform] {
        PresencePlatform.allCases.filter { settings.handles[$0] != nil || PresenceTrends.latest(snapshots, $0) != nil }
    }

    var lastSnapshot: PresenceSnapshot? { snapshots.last }

    func state(_ platform: PresencePlatform) -> PresenceCardState {
        PresenceTrends.state(snapshots, platform, handle: settings.handles[platform])
    }

    /// When the Worker measures next on its own, in this phone's time ("6:00 AM").
    var nextRunText: String {
        PresenceDay.nextRun(after: Date()).formatted(date: .omitted, time: .shortened)
    }

    func series(_ platform: PresencePlatform, _ metric: String) -> [PresencePoint] {
        PresenceTrends.series(snapshots, platform, metric)
    }

    static func describe(_ error: Error) -> String {
        if case APIError.rejected(404, _) = error { return "The nowfrog Worker has no Presence yet (deploy pending)." }
        return AppEnvironment.describe(error)
    }
}

extension PresencePlatform {
    var symbol: String {
        switch self {
        case .youtube: return "play.rectangle.fill"
        case .scopus: return "books.vertical.fill"
        case .linkedin: return "briefcase.fill"
        case .tiktok: return "music.note"
        case .instagram: return "camera.fill"
        case .scholar: return "graduationcap.fill"
        }
    }

    var tint: Color {
        switch self {
        case .youtube: return Color(hex: 0xff3b30)
        case .scopus: return Color(hex: 0xff8200)
        case .linkedin: return Color(hex: 0x0a66c2)
        case .tiktok: return Color(hex: 0x25f4ee)
        case .instagram: return Color(hex: 0xc13584)
        case .scholar: return Color(hex: 0x4285f4)
        }
    }
}
