import SwiftUI
import NowfrogCore

/// What the Queue screens show: the offline copy with the phone's queued changes on top, kept current from the store.
@MainActor @Observable
final class SocialModel {
    private(set) var snapshot = SocialSnapshot.empty
    private(set) var serverLog: [SocialLogEntry] = []
    private(set) var activity: [ActivityEvent] = []
    private(set) var version: Int?
    private(set) var lastPull: Date?
    private(set) var pendingCount = 0
    private(set) var loggedIn = true
    private(set) var loaded = false
    var working: String?
    /// One line for an alert (errors, fill results).
    var notice: String?
    /// The channel the lists show; nil = every channel.
    var channelFilter: String?

    @ObservationIgnored private var listening: Task<Void, Never>?
    let stores = SocialStores.shared
    var store: SocialStore { stores.store }

    var state: SocialState { snapshot.state }
    var isLegacy: Bool { (version ?? state.api) < 2 }
    var defaultChannel: String? { state.activeChannelId }

    // MARK: Lifecycle

    func start(_ env: AppEnvironment) async {
        loggedIn = await env.isLoggedIn(.bufferbuddy)
        guard listening == nil else { return }
        let store = self.store
        await store.load()
        await reloadExtras()
        loaded = true
        listening = Task { [weak self] in
            for await snap in await store.changes() {
                guard let self else { return }
                self.snapshot = snap
                await self.reloadExtras()
            }
        }
    }

    func stop() {
        listening?.cancel()
        listening = nil
    }

    private func reloadExtras() async {
        serverLog = await store.log()
        activity = await store.activity()
        version = await store.apiVersion
        lastPull = await store.lastPull
        pendingCount = await store.pendingCount
    }

    /// Pull to refresh: sends queued changes, then reloads everything.
    func refresh(_ env: AppEnvironment) async {
        loggedIn = await env.isLoggedIn(.bufferbuddy)
        guard loggedIn else { return }
        await env.sync(.bufferbuddy)
        if case .error(let message) = env.statuses[.bufferbuddy]?.state { notice = message }
        await reloadExtras()
    }

    // MARK: Queries

    func channel(_ id: String?) -> SocialChannel? { state.channel(id) }

    /// The channel a post belongs to (posts saved before channels existed go to the default one).
    func channel(of d: SocialDraft) -> SocialChannel? {
        state.channel(SocialQueries.channelId(of: d, defaultChannel: defaultChannel))
    }

    func drafts(_ list: SocialList, sort: SocialSort, query: String = "") -> [SocialDraft] {
        let items = SocialQueries.filter(snapshot.drafts, list: list, channel: channelFilter, defaultChannel: defaultChannel,
                                         query: query, now: Date())
        return SocialQueries.sort(items, by: sort)
    }

    func counts(channel: String?) -> SocialCounts {
        SocialQueries.counts(snapshot.drafts, channel: channel, defaultChannel: defaultChannel, now: Date())
    }

    func draft(_ ref: String) -> SocialDraft? { snapshot.drafts.first { $0.matches(ref) } }

    /// Channels a new post can go to: active ones, the default first.
    var postableChannels: [SocialChannel] {
        state.activeChannels.sorted { a, b in
            if a.id == defaultChannel { return true }
            if b.id == defaultChannel { return false }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }

    // MARK: Writes (offline-safe)

    @discardableResult
    func perform(_ op: SocialOp) async -> Bool {
        do {
            try await stores.perform(op)
            pendingCount = await store.pendingCount
            return true
        } catch {
            notice = AppEnvironment.describe(error)
            return false
        }
    }

    // MARK: Online-only actions

    func fill(channelId: String?, env: AppEnvironment) async {
        await online("Checking the queue…") { api, version in
            // Changes made on the phone go first, so the fill sees them.
            await env.sync(.bufferbuddy)
            let run = try await api.fill(version: version, channelId: channelId)
            self.notice = Self.describe(run)
            await env.sync(.bufferbuddy)
        }
    }

    func sendNow(_ d: SocialDraft, env: AppEnvironment) async {
        await online("Sending…") { api, version in
            await env.sync(.bufferbuddy)
            guard let ref = await self.store.resolve(d.ref) else { throw APIError.rejected(status: 409, message: "Wait until this post reaches the server.") }
            let updated = try await api.sendNow(ref: ref, version: version)
            await self.store.patchServerDraft(updated)
            self.notice = updated.status == .queued ? "Sent to Buffer." : (updated.lastError ?? "Buffer did not take the post.")
            await env.sync(.bufferbuddy)
        }
    }

    func refreshChannels(env: AppEnvironment) async {
        await online("Asking Buffer…") { api, version in
            let r = try await api.refreshChannels(version: version)
            if let e = r.error { self.notice = "Buffer could not be reached: \(e). Showing the last known channels." }
            await env.sync(.bufferbuddy)
        }
    }

    func syncStatus(env: AppEnvironment) async {
        await online("Checking what was published…") { api, version in
            try await api.syncStatus(version: version)
            await env.sync(.bufferbuddy)
        }
    }

    func organizations() async -> [SocialOrganization] {
        var out: [SocialOrganization] = []
        await online(nil) { api, _ in out = try await api.organizations() }
        return out
    }

    func setPlan(_ plan: String, env: AppEnvironment) async {
        await online("Saving…") { api, version in
            try await api.setPlan(plan, version: version)
            await env.sync(.bufferbuddy)
        }
    }

    private func online(_ label: String?, _ body: (SocialAPI, Int) async throws -> Void) async {
        if let label { working = label }
        defer { working = nil }
        do {
            let (api, version) = try await stores.api()
            try await body(api, version)
        } catch {
            notice = AppEnvironment.describe(error)
        }
        await reloadExtras()
    }

    static func describe(_ run: SocialFillRun) -> String {
        var lines = [run.summary]
        if run.channels.count > 1 {
            for c in run.channels {
                var line = "\(c.channelName): \(c.filled) queued"
                if let size = c.queueSize { line += " · \(size) in Buffer" }
                if let e = c.error { line += " · \(e)" }
                lines.append(line)
            }
        } else if let e = run.channels.first?.error {
            lines.append(e)
        }
        return lines.joined(separator: "\n")
    }
}

extension SocialChannel {
    /// The network's symbol and colour, for chips and rows.
    var tint: Color {
        switch service {
        case "tiktok": return Color(red: 0.0, green: 0.78, blue: 0.78)
        case "instagram": return Color(red: 0.88, green: 0.19, blue: 0.42)
        case "linkedin": return Color(red: 0.04, green: 0.40, blue: 0.76)
        case "facebook": return Color(red: 0.09, green: 0.47, blue: 0.95)
        case "youtube": return .red
        default: return .accentColor
        }
    }

    /// "Personal profile", "Business" … for the channel row.
    var kindLabel: String? {
        switch kind {
        case "personal": return "Personal profile"
        case "page": return service == "linkedin" ? "Company page" : "Page"
        case "business": return "Business"
        case "creator": return "Creator"
        default: break
        }
        if service == "linkedin" { return channelType == "page" ? "Company page" : "Personal profile" }
        if service == "instagram" { return channelType == "business" ? "Business" : "Not linked to a Facebook Page" }
        return nil
    }

    var usesReminders: Bool { schedulingType == .notification }
}
