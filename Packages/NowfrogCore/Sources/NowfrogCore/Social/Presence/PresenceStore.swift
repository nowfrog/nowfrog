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
}

public struct PresenceSyncReport: Equatable, Sendable {
    public var newSnapshots: Int
    public var pushedHandles: Bool
}

/// The Presence section's files in `Documents/Presence/`: `settings.json` (handles), `snapshots.json` (every day
/// received from the Worker, oldest first) and `activity.jsonl`.
public actor PresenceStore {
    public let directory: URL
    public let activity: ActivityLog
    private var cachedSnapshots: [PresenceSnapshot]?
    private var cachedSettings: PresenceSettings?

    public init(directory: URL) {
        self.directory = directory
        self.activity = ActivityLog(directory: directory)
    }

    private var snapshotsURL: URL { directory.appendingPathComponent("snapshots.json") }
    private var settingsURL: URL { directory.appendingPathComponent("settings.json") }

    // MARK: Settings

    public func settings() -> PresenceSettings {
        if let cachedSettings { return cachedSettings }
        let s = (try? JSONFileStore.makeDecoder().decode(PresenceSettings.self, from: Data(contentsOf: settingsURL))) ?? PresenceSettings()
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
    /// each new day's good readings go into the activity log (one event per platform).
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
        let events = added.sorted { $0.date < $1.date }.flatMap(Self.events)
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
        let added = try merge(fetched)
        return PresenceSyncReport(newSnapshots: added, pushedHandles: pushed)
    }

    /// Asks the Worker to measure now (also updates today's stored snapshot there).
    public func takeSnapshotNow(_ client: PresenceClient) async throws -> PresenceSnapshot {
        let s = try await client.takeSnapshot()
        try merge([s])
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
