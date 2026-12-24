import SwiftUI
import NowfrogCore

/// Presence as the screens see it: the snapshots and handles in Documents/Presence, synced with the nowfrog Worker.
@MainActor @Observable
final class PresenceModel {
    private(set) var snapshots: [PresenceSnapshot] = []
    /// The latest papers list per academic profile (Documents/Presence/papers.json).
    private(set) var papers = PresencePapersRecord()
    /// Scopus measured from this phone with the owner's key (it works only on the UniMe network).
    private(set) var scopusPhone: ScopusPhoneState = .idle
    /// Google Scholar fetched from this phone (Google blocks the Worker's addresses) and posted to the Worker.
    private(set) var scholarPhone: ScholarPhoneState = .idle
    /// Whether an Elsevier key is in the Keychain (the key itself is never kept here).
    private(set) var hasScopusKey = false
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
    /// For the phone's own calls to api.elsevier.com. Set by `AppEnvironment`.
    @ObservationIgnored var transport: (any HTTPTransport)?
    @ObservationIgnored private var lastScopusTry: Date?
    @ObservationIgnored private var lastScholarTry: Date?
    /// The Worker answered that it has no Elsevier key: not asked again this session.
    @ObservationIgnored private var workerHasNoScopusKey = false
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
        papers = await store.papers()
        hasScopusKey = ScopusKeyStore.load() != nil
    }

    /// The Presence screen appeared: Scopus and Scholar from the phone when not tried in the last half hour.
    func opened() async {
        await reload()
        await measureScopusOnPhone(force: false)
        await measureScholarOnPhone(force: false)
    }

    /// At most once an hour when the app comes to the foreground.
    func becameActive() {
        if let lastSync, Date().timeIntervalSince(lastSync) < 3600 { return }
        Task { await sync() }
    }

    /// `userInitiated` (pull to refresh, Sync): Scholar is fetched from the phone again even within the half hour.
    func sync(userInitiated: Bool = false) async {
        guard !isSyncing else { return }
        guard let api = await api() else {
            syncProblem = "Log in to nowfrog in Settings to collect a snapshot every day."
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let client = PresenceClient(api: api)
            let report = try await store.sync(client)
            // An older Worker has no papers route yet: the numbers still sync.
            try? await store.syncPapers(client)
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
        await measureScopusOnPhone(force: false)
        await measureScholarOnPhone(force: userInitiated)
        await measureNewProfiles()
    }

    /// Reads Scopus with the key in the Keychain straight from api.elsevier.com and posts the reading to the Worker.
    /// With no key typed on this phone, the Worker's own key is fetched once into the Keychain (a typed key overrides
    /// it). A 401/403 means the phone is not on the UniMe network: noted quietly, not an error.
    func measureScopusOnPhone(force: Bool) async {
        guard let handle = settings.handles[.scopus], let transport else { return }
        if scopusPhone == .reading { return }
        if !force, let lastScopusTry, Date().timeIntervalSince(lastScopusTry) < 1800 { return }
        guard let api = await api() else { return }
        guard let key = await scopusKey(api) else { return }
        lastScopusTry = Date()
        scopusPhone = .reading
        do {
            let reading = try await ScopusPhoneClient(apiKey: key, transport: transport).read(handle: handle)
            try await store.postPhoneReading(reading, platform: .scopus, client: PresenceClient(api: api))
            scopusPhone = .updated(Date())
            await reload()
        } catch ScopusPhoneError.networkGated {
            scopusPhone = .gated
        } catch is CancellationError {
            scopusPhone = .idle
            lastScopusTry = nil
        } catch {
            scopusPhone = .failed(Self.describe(error))
        }
    }

    /// Fetches the public Scholar profile page from this phone like mobile Safari and posts it to the Worker, which
    /// parses it as its own run would (Google answers the Worker 403). A captcha keeps the last value.
    func measureScholarOnPhone(force: Bool) async {
        guard let handle = settings.handles[.scholar], let transport else { return }
        if scholarPhone == .reading { return }
        if !force, let lastScholarTry, Date().timeIntervalSince(lastScholarTry) < 1800 { return }
        guard let api = await api() else { return }
        lastScholarTry = Date()
        scholarPhone = .reading
        do {
            let page = try await ScholarPhoneClient(transport: transport).fetch(handle: handle)
            try await store.postScholarPage(page, client: PresenceClient(api: api))
            scholarPhone = .updated(Date())
            await reload()
        } catch ScholarPhoneError.captcha {
            scholarPhone = .captcha
        } catch is CancellationError {
            scholarPhone = .idle
            lastScholarTry = nil
        } catch {
            scholarPhone = .failed(Self.describe(error))
        }
    }

    /// The key in the Keychain, or the Worker's (stored in the Keychain on first use). nil when neither exists.
    private func scopusKey(_ api: APIClient) async -> String? {
        if let key = ScopusKeyStore.load() { return key }
        guard !workerHasNoScopusKey else { return nil }
        do {
            guard let key = try await PresenceClient(api: api).scopusKey() else {
                workerHasNoScopusKey = true
                return nil
            }
            ScopusKeyStore.save(key)
            hasScopusKey = ScopusKeyStore.load() != nil
            return key
        } catch {
            // Offline or an older Worker: asked again next time.
            return nil
        }
    }

    /// Saves (or with nil removes) the Elsevier key in the Keychain and measures Scopus right away.
    func setScopusKey(_ key: String?) async {
        ScopusKeyStore.save(key)
        hasScopusKey = ScopusKeyStore.load() != nil
        scopusPhone = .idle
        // Removing the typed key falls back to the Worker's key.
        workerHasNoScopusKey = false
        await measureScopusOnPhone(force: true)
    }

    /// Profiles set after the day's 05:00 UTC run would otherwise wait until tomorrow: measure them now, once.
    private func measureNewProfiles() async {
        let handles = settings.handles
        guard !PresenceTrends.unmeasured(snapshots, handles: handles).isEmpty, autoMeasured != handles else { return }
        autoMeasured = handles
        await takeSnapshotNow(byUser: false)
    }

    /// `byUser`: the Take Snapshot Now button (counted in Activity); false when the app measures new profiles itself.
    func takeSnapshotNow(byUser: Bool = true) async {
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
            let snap = try await store.takeSnapshotNow(client, byUser: byUser)
            try? await store.syncPapers(client)
            await reload()
            await measureScopusOnPhone(force: true)
            await measureScholarOnPhone(force: true)
            // The day as stored after the phone's own readings (Scopus, Scholar) joined it.
            let day = snapshots.first { $0.date == snap.date } ?? snap
            let ok = day.readings.filter { $0.status == .ok }.count
            let tried = day.readings.filter { $0.status != .skipped }.count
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
                await takeSnapshotNow(byUser: false)
            }
        } catch {
            // The file is saved before the push: the Worker gets the handles on the next sync.
            banner = "Saved on this phone · \(Self.describe(error))"
            await reload()
        }
    }

    // MARK: Reading

    /// Platforms with a handle or with history, in the order the owner gave them (Reorder Cards), else the fixed one.
    var platforms: [PresencePlatform] {
        let shown = PresencePlatform.allCases.filter { settings.handles[$0] != nil || PresenceTrends.latest(snapshots, $0) != nil }
        return PresenceCardOrder.apply(shown, saved: cardOrder)
    }

    /// The saved card order (platform raw values), kept on this phone only.
    private(set) var cardOrder: [String] = UserDefaults.standard.stringArray(forKey: PresenceModel.cardOrderKey) ?? []
    static let cardOrderKey = "presence.cardOrder"

    /// Saves a new order for the cards (from the Reorder Cards sheet).
    func setCardOrder(_ order: [PresencePlatform]) {
        cardOrder = order.map(\.rawValue)
        UserDefaults.standard.set(cardOrder, forKey: Self.cardOrderKey)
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

    /// The platform's papers, when they were read for the profile set now.
    func paperList(_ platform: PresencePlatform) -> PresencePaperList? {
        guard let list = papers.list(platform), let handle = settings.handles[platform],
              platform.normalizedHandle(list.handle) == handle else { return nil }
        return list
    }

    /// For Scopus with the key on this phone: the quiet line that replaces a 401/403 (from the phone or the Worker).
    var scopusQuietLine: String? {
        guard hasScopusKey, settings.handles[.scopus] != nil else { return nil }
        var refused = scopusPhone == .gated
        switch state(.scopus) {
        case .unavailable(_, let reason): refused = refused || PresenceScopus.isAccessRefusal(reason)
        case .measured(_, let problem?): refused = refused || PresenceScopus.isAccessRefusal(problem)
        default: break
        }
        guard refused else { return nil }
        let day = PresenceTrends.latestGood(snapshots, .scopus)?.day
        return PresenceScopus.quietLine(lastGoodDay: day.map(PresencePlatformView.dayLabel))
    }

    /// For Scholar: "Updated from your iPhone · day" (or the captcha note) instead of the Worker's 403.
    var scholarQuietLine: String? {
        guard settings.handles[.scholar] != nil else { return nil }
        return PresenceScholar.quietLine(snapshots, captcha: scholarPhone == .captcha, dayLabel: PresencePlatformView.dayLabel)
    }

    /// The quiet line for a platform's card, if any.
    func quietLine(_ platform: PresencePlatform) -> String? {
        switch platform {
        case .scopus: return scopusQuietLine
        case .scholar: return scholarQuietLine
        default: return nil
        }
    }

    /// The symbol next to the quiet line.
    func quietSymbol(_ platform: PresencePlatform) -> String {
        guard platform == .scholar else { return "building.columns" }
        return scholarPhone == .captcha ? "hand.raised" : "iphone"
    }

    static func describe(_ error: Error) -> String {
        if case APIError.rejected(404, _) = error { return "The nowfrog Worker has no Presence yet (deploy pending)." }
        return AppEnvironment.describe(error)
    }
}

enum ScholarPhoneState: Equatable {
    case idle
    case reading
    case updated(Date)
    /// Google showed its captcha: the last value stays.
    case captcha
    case failed(String)
}

enum ScopusPhoneState: Equatable {
    case idle
    case reading
    case updated(Date)
    /// The key was refused from this network (not on UniMe).
    case gated
    case failed(String)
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
