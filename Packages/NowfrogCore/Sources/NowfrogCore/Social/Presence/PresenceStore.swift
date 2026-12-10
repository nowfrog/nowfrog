import Foundation

/// The nowfrog Worker's Presence routes (worker/src/presence.ts).
public struct PresenceClient: Sendable {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func config() async throws -> [PresencePlatform: String] {
        let raw: [String: String] = try await api.get("presence/config")
        var out: [PresencePlatform: String] = [:]
        for (k, v) in raw { if let p = PresencePlatform(rawValue: k) { out[p] = v } }
        return out
    }

    @discardableResult
    public func putConfig(_ handles: [PresencePlatform: String]) async throws -> [String: String] {
        try await api.send("PUT", "presence/config", body: handles)
    }

    public func snapshots(since day: String?) async throws -> [PresenceSnapshot] {
        try await api.get("presence/snapshots", query: day.map { ["since": $0] } ?? [:])
    }

    public func takeSnapshot() async throws -> PresenceSnapshot {
        try await api.send("POST", "presence/snapshot", body: [String: String]())
    }

    /// The latest papers list per academic profile.
    public func papers() async throws -> PresencePapersRecord {
        try await api.get("presence/papers")
    }

    /// The Worker's Elsevier key (it works only from the university network, where the phone reads Scopus itself);
    /// nil when the Worker has none. The app keeps it in the Keychain, never in a file.
    public func scopusKey() async throws -> String? {
        struct Answer: Decodable { let key: String? }
        do {
            let a: Answer = try await api.get("presence/scopus-key")
            let key = a.key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return key.isEmpty ? nil : key
        } catch APIError.rejected(404, _) {
            return nil
        }
    }

    /// The Scholar profile page fetched by the phone (Google blocks the Worker); the Worker parses it and returns today's
    /// snapshot as stored. A captcha page answers 422 `code: captcha`.
    public func postScholarPage(_ page: ScholarPhonePage) async throws -> PresenceSnapshot {
        let r: HTTPResponse
        do {
            r = try await api.raw("POST", "presence/readings/scholar", query: ["user": page.id], body: page.html,
                                  headers: ["Content-Type": "text/html; charset=utf-8"])
        } catch APIError.rejected(422, let message) where message.localizedCaseInsensitiveContains("captcha") {
            throw ScholarPhoneError.captcha
        }
        return try api.decode(r)
    }

    /// A reading measured on the phone (Scopus on the university network); returns today's snapshot as stored.
    public func postReading(_ reading: ScopusPhoneReading, platform: PresencePlatform) async throws -> PresenceSnapshot {
        try await api.send("POST", "presence/readings/\(platform.rawValue)", body: reading)
    }
}

public struct PresenceSyncReport: Equatable, Sendable {
    public var newSnapshots: Int
    public var pushedHandles: Bool
}

/// The Presence section's files in `Documents/Presence/`: `settings.json` (handles), `snapshots.json` (every day
/// received from the Worker, oldest first), `papers.json` (the latest papers list per academic profile) and
/// `activity.jsonl`.
public actor PresenceStore {
    public let directory: URL
    public let activity: ActivityLog
    private var cachedSnapshots: [PresenceSnapshot]?
    private var cachedSettings: PresenceSettings?
    private var cachedPapers: PresencePapersRecord?

    public init(directory: URL) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
    }

    private var snapshotsURL: URL { directory.appendingPathComponent("snapshots.json") }
    private var settingsURL: URL { directory.appendingPathComponent("settings.json") }
    private var papersURL: URL { directory.appendingPathComponent("papers.json") }

    // MARK: Papers

    public func papers() -> PresencePapersRecord {
        if let cachedPapers { return cachedPapers }
        let r = (try? JSONFileStore.makeDecoder().decode(PresencePapersRecord.self, from: Data(contentsOf: papersURL))) ?? PresencePapersRecord()
        cachedPapers = r
        return r
    }

    private func savePapers(_ record: PresencePapersRecord) throws {
        try SectionFiles.write(record, to: papersURL)
        cachedPapers = record
    }

    /// Pulls the Worker's papers record and keeps it for offline use.
    public func syncPapers(_ client: PresenceClient) async throws {
        let remote = try await client.papers()
        let merged = papers().merged(withRemote: remote)
        if merged != papers() { try savePapers(merged) }
    }

    /// Posts a reading measured on the phone, stores the day the Worker returns and the papers list.
    @discardableResult
    public func postPhoneReading(_ reading: ScopusPhoneReading, platform: PresencePlatform, client: PresenceClient,
                                 now: Date = Date()) async throws -> PresenceSnapshot {
        let snap = try await client.postReading(reading, platform: platform)
        try merge([snap])
        if let p = reading.papers {
            var record = papers()
            record.set(PresencePaperList(platform: platform, handle: reading.handle, takenAt: now, total: p.total, complete: p.complete,
                                         papers: p.papers))
            try savePapers(record)
        }
        return snap
    }

    /// Posts the Scholar page the phone fetched, stores the day the Worker returns, then its papers record (the Worker
    /// parsed the papers from the page).
    @discardableResult
    public func postScholarPage(_ page: ScholarPhonePage, client: PresenceClient) async throws -> PresenceSnapshot {
        let snap = try await client.postScholarPage(page)
        try merge([snap])
        try? await syncPapers(client)
        return snap
    }

    // MARK: Settings

    public func settings() -> PresenceSettings {
        if let cachedSettings { return cachedSettings }
        // Cleaned on read too: older files kept a pasted Scholar link ("citations?user=…&hl=…") as the handle.
        let s = ((try? JSONFileStore.makeDecoder().decode(PresenceSettings.self, from: Data(contentsOf: settingsURL))) ?? PresenceSettings()).cleaned()
        cachedSettings = s
        return s
    }

    public func saveSettings(_ settings: PresenceSettings) throws {
        let clean = settings.cleaned()
        try SectionFiles.write(clean, to: settingsURL)
        cachedSettings = clean
    }

    // MARK: Snapshots

    public func snapshots() -> [PresenceSnapshot] {
        if let cachedSnapshots { return cachedSnapshots }
        let list = (try? JSONFileStore.makeDecoder().decode([PresenceSnapshot].self, from: Data(contentsOf: snapshotsURL))) ?? []
        let sorted = list.sorted { $0.date < $1.date }
        cachedSnapshots = sorted
        return sorted
    }

    /// Adds days not seen yet and replaces a day with a later-taken copy. Returns how many days were new;
    /// each new day's good readings go into the activity log (one event per platform), marked `.sync`: a measurement
    /// is the Worker's or the phone's doing, never a user action (only Take Snapshot Now is, `takeSnapshotNow`).
    @discardableResult
    public func merge(_ incoming: [PresenceSnapshot]) throws -> Int {
        var byDay = Dictionary(snapshots().map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        var added: [PresenceSnapshot] = []
        var changed = false
        for s in incoming where PresenceDay.date(s.date) != nil {
            if let existing = byDay[s.date] {
                if s.takenAt > existing.takenAt {
                    byDay[s.date] = s
                    changed = true
                }
            } else {
                byDay[s.date] = s
                added.append(s)
                changed = true
            }
        }
        guard changed else { return 0 }
        let sorted = byDay.values.sorted { $0.date < $1.date }
        try SectionFiles.write(sorted, to: snapshotsURL)
        cachedSnapshots = sorted
        let events = added.sorted { $0.date < $1.date }.flatMap(Self.events).map { e -> ActivityEvent in
            var marked = e
            marked.origin = .sync
            return marked
        }
        try? activity.append(events)
        return added.count
    }

    static func events(_ s: PresenceSnapshot) -> [ActivityEvent] {
        s.readings.compactMap { r -> ActivityEvent? in
            guard r.status == .ok, let h = r.headline else { return nil }
            return ActivityEvent(section: .presence, kind: .measured, itemId: r.platform.rawValue,
                                 title: "\(r.platform.name) · \(PresenceFormat.count(h.value)) \(h.metric.label.lowercased())",
                                 at: s.takenAt, value: Decimal(h.value))
        }
    }

    // MARK: Worker

    /// Reconciles the handles (this phone's file wins, except an empty phone adopts the Worker's), then pulls the
    /// snapshots from the last day it has (inclusive, so a same-day rerun arrives too).
    public func sync(_ client: PresenceClient) async throws -> PresenceSyncReport {
        let local = settings().handles
        let remote = try await client.config()
        var pushed = false
        if local.isEmpty && !remote.isEmpty {
            try saveSettings(PresenceSettings(handles: remote))
        } else if local != remote {
            try await client.putConfig(local)
            pushed = true
        }
        let since = snapshots().last?.date
        let fetched = try await client.snapshots(since: since)
        // The Worker's daily measurements (and, on a first sync, its whole history): not things the user did.
        let added = try merge(fetched)
        return PresenceSyncReport(newSnapshots: added, pushedHandles: pushed)
    }

    /// Asks the Worker to measure now (also updates today's stored snapshot there). `byUser` (Take Snapshot Now) is
    /// the one Presence user action: logged as a single counted event, even when the day was already measured. The
    /// app measuring new profiles by itself passes false.
    public func takeSnapshotNow(_ client: PresenceClient, byUser: Bool = true) async throws -> PresenceSnapshot {
        let s = try await client.takeSnapshot()
        try merge([s])
        guard byUser else { return s }
        let read = s.readings.filter { $0.status == .ok }.count
        try? activity.append(ActivityEvent(section: .presence, kind: .snapshotTaken, itemId: s.date,
                                           title: "Took a snapshot · \(read) \(read == 1 ? "profile" : "profiles")",
                                           at: s.takenAt, value: Decimal(read)))
        return s
    }

    /// Saves the handles and sends them to the Worker. Returns whether the handles changed (worth measuring now).
    @discardableResult
    public func saveAndPush(_ settings: PresenceSettings, client: PresenceClient?) async throws -> Bool {
        let before = self.settings().handles
        try saveSettings(settings)
        let after = self.settings().handles
        if let client { try await client.putConfig(after) }
        return after != before
    }
}
