import Foundation

/// What Andrea already saw of the import cards (Application Support, internal state).
public struct YouTubeImportSeen: Codable, Equatable, Sendable {
    /// `lastImportAt` of the import whose card was opened or dismissed.
    public var seenImport: String?
    /// The `reference` the "no new export" card was dismissed for: it comes back only after the next import.
    public var staleDismissedFor: String?

    public init(seenImport: String? = nil, staleDismissedFor: String? = nil) {
        self.seenImport = seenImport
        self.staleDismissedFor = staleDismissedFor
    }

    public mutating func dismiss(_ card: YouTubeImportCard) {
        switch card {
        case .imported(_, _, let key): seenImport = key
        case .stale(_, let key): staleDismissedFor = key
        case .importing: break
        }
    }
}

/// The YouTube row on Today, from the app's own import (`YouTubeTakeoutImporter`): "Importing YouTube history… 2/3
/// files" while it runs, "New YouTube data imported · 412 views · Time Spent updated" once per import, or, when no
/// export arrived for more than `staleDays`, a gentle reminder that Google Takeout's 2-month export may be off.
public enum YouTubeImportCard: Equatable, Sendable {
    case importing(done: Int, total: Int)
    case imported(views: Int, pending: Int, key: String)
    case stale(days: Int, key: String)

    /// Takeout exports every 2 months: a week and a half of slack before the reminder.
    public static let staleDays = 70

    /// `historyUpdatedAt`: the Worker's daily totals' `updatedAt` (a history imported before the app did it, by the
    /// PC script): the reminder counts from it when the app never imported.
    public static func make(state: YouTubeTakeoutState?, progress: YouTubeTakeoutImporter.Progress?, historyUpdatedAt: String?,
                            seen: YouTubeImportSeen, now: Date) -> YouTubeImportCard? {
        if let progress, progress.phase != .durations {
            return .importing(done: min(progress.done + 1, progress.total), total: progress.total)
        }
        let last = state?.lastImportAt
        guard let ref = last ?? historyUpdatedAt.flatMap(date) else { return nil }
        let key = stamp(ref)
        let days = Int(now.timeIntervalSince(ref) / 86_400)
        if days > staleDays {
            return seen.staleDismissedFor == key ? nil : .stale(days: days, key: key)
        }
        if let last, let state, state.lastNewViews > 0, seen.seenImport != stamp(last) {
            return .imported(views: state.lastNewViews, pending: state.lastPending, key: stamp(last))
        }
        return nil
    }

    static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    public var title: String {
        switch self {
        case .importing: return "Importing YouTube history…"
        case .imported: return "New YouTube data imported"
        case .stale: return "No new YouTube export yet"
        }
    }

    public var detail: String {
        switch self {
        case .importing(let done, let total):
            return "\(done)/\(total) file\(total == 1 ? "" : "s") · from your Google Takeout export on Drive"
        case .imported(let views, let pending, _):
            let n = "\(YouTubeImportCard.grouped(views)) view\(views == 1 ? "" : "s")"
            return pending > 0 ? "\(n) · Time Spent updated · \(pending) durations still being looked up" : "\(n) · Time Spent updated"
        case .stale:
            return "Check that Google Takeout's 2-month export is still on."
        }
    }

    /// The whole line, as the spec words it (accessibility and tests).
    public var line: String { "\(title) · \(detail)" }

    /// 12,345 (the interface is in English).
    static func grouped(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + out
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
