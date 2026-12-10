import Foundation

// nowfrog: the history of the milestones (Milestones screen): when each one was reached. The tracker records the date
// of the milestones a check finds (`MilestoneTracker`); the ones reached before this history existed, at the first run
// or at a catalogue change get an unknown date (0). Saved as a JSON object `{"hours:100": ms}` in app_state
// `stats.milestonesReachedAt`.

/// A reached milestone with when it was reached (nil = unknown: reached before the history existed).
public struct MilestoneHistoryEntry: Equatable, Sendable, Identifiable {
    public var milestone: Milestone
    public var reachedAt: Int64?
    public var id: String { milestone.key }
    public init(milestone: Milestone, reachedAt: Int64?) { self.milestone = milestone; self.reachedAt = reachedAt }
}

public enum MilestoneHistory {
    /// Date saved for a milestone reached at an unknown time.
    public static let unknownDate: Int64 = 0

    /// Saved dates by milestone key; unknown keys and unreadable values are skipped, an unreadable value is empty.
    public static func parse(_ raw: String?) -> [String: Int64] {
        guard let raw, let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        var out: [String: Int64] = [:]
        for (key, value) in object {
            guard Celebrations.parseMilestoneKey(key) != nil, let n = value as? NSNumber else { continue }
            out[key] = max(unknownDate, n.int64Value)
        }
        return out
    }

    public static func encode(_ dates: [String: Int64]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: dates, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The dates after a check: the milestones just reached (`fresh`) dated `nowMs`, every other reached one without a
    /// date gets the unknown date. A date once saved never changes.
    public static func merge(_ dates: [String: Int64], reached: [Milestone], fresh: [Milestone], nowMs: Int64) -> [String: Int64] {
        var out = dates
        for m in fresh where out[m.key] == nil { out[m.key] = nowMs }
        for m in reached where out[m.key] == nil { out[m.key] = unknownDate }
        return out
    }

    /// Every reached milestone (the dated ones and the tracker's seen and pending `kept`), newest first; the ones with
    /// an unknown date after, from the most important.
    public static func entries(_ dates: [String: Int64], kept: [Milestone]) -> [MilestoneHistoryEntry] {
        let all = Celebrations.milestonesOf(Array(dates.keys) + kept.map(\.key))
        let entries = all.map { m -> MilestoneHistoryEntry in
            let at = dates[m.key] ?? unknownDate
            return MilestoneHistoryEntry(milestone: m, reachedAt: at > unknownDate ? at : nil)
        }
        let dated = entries.filter { $0.reachedAt != nil }.sorted { a, b in
            if a.reachedAt! != b.reachedAt! { return a.reachedAt! > b.reachedAt! }
            return Celebrations.byImportance(a.milestone, b.milestone)
        }
        // `all` is already from the most important
        return dated + entries.filter { $0.reachedAt == nil }
    }

    /// The history from the library: saved dates plus the tracker's seen and pending milestones.
    public static func load(_ settings: any StatsSettingsStore) async throws -> [MilestoneHistoryEntry] {
        async let datesResult = settings.setting(StatsSettingKeys.milestonesReachedAt)
        async let seenResult = settings.setting(StatsSettingKeys.milestonesSeen)
        async let pendingResult = settings.setting(StatsSettingKeys.milestonesPending)
        let keys = (Celebrations.parseKeyList(try await seenResult) ?? []) + (Celebrations.parseKeyList(try await pendingResult) ?? [])
        return entries(parse(try await datesResult), kept: Celebrations.milestonesOf(keys))
    }
}
