import Foundation

/// The Worker's record of the last Google Takeout import (`GET /youtube/import-status`): the PC's scheduled task
/// ("nowfrog YouTube Takeout", `scripts/youtube_takeout.py`) reads each new export from Google Drive for Desktop's
/// folder and posts the views; the Worker notes when a run brought new views and how many. Counts and times only,
/// never a video.
public struct YouTubeImportStatus: Equatable, Sendable {
    /// When the last import that brought new views arrived (ISO 8601); nil before the first one.
    public var lastImportAt: String?
    /// New views of that import.
    public var newViews: Int
    /// Imports with new views so far.
    public var imports: Int
    /// Views in the whole history.
    public var views: Int
    /// Videos whose duration the Worker is still looking up.
    public var pending: Int
    /// When the history or the durations last changed (also set by imports older than the status record).
    public var historyUpdatedAt: String?

    public init(lastImportAt: String? = nil, newViews: Int = 0, imports: Int = 0, views: Int = 0, pending: Int = 0,
                historyUpdatedAt: String? = nil) {
        self.lastImportAt = lastImportAt
        self.newViews = newViews
        self.imports = imports
        self.views = views
        self.pending = pending
        self.historyUpdatedAt = historyUpdatedAt
    }

    /// The time the staleness is measured from: the last import, else (history imported before the Worker kept the
    /// record) the history's last change; nil when YouTube was never imported.
    public var reference: String? { lastImportAt ?? historyUpdatedAt }
}

extension YouTubeImportStatus: Codable {
    private enum CodingKeys: String, CodingKey { case lastImportAt, newViews, imports, views, pending, historyUpdatedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastImportAt = try? c.decodeIfPresent(String.self, forKey: .lastImportAt)
        newViews = (try? c.decodeIfPresent(Int.self, forKey: .newViews)) ?? 0
        imports = (try? c.decodeIfPresent(Int.self, forKey: .imports)) ?? 0
        views = (try? c.decodeIfPresent(Int.self, forKey: .views)) ?? 0
        pending = (try? c.decodeIfPresent(Int.self, forKey: .pending)) ?? 0
        historyUpdatedAt = try? c.decodeIfPresent(String.self, forKey: .historyUpdatedAt)
    }
}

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
        }
    }
}

/// The YouTube row on Today: "New YouTube data imported · 412 views · Time Spent updated" once per import, or, when no
/// export arrived for more than `staleDays`, a gentle reminder that Google Takeout's 2-month export may be off.
public enum YouTubeImportCard: Equatable, Sendable {
    case imported(views: Int, pending: Int, key: String)
    case stale(days: Int, key: String)

    /// Takeout exports every 2 months: a week and a half of slack before the reminder.
    public static let staleDays = 70

    public static func make(_ status: YouTubeImportStatus?, seen: YouTubeImportSeen, now: Date) -> YouTubeImportCard? {
        guard let status, let ref = status.reference, let refDate = YouTubeImportCard.date(ref) else { return nil }
        let days = Int(now.timeIntervalSince(refDate) / 86_400)
        if days > staleDays {
            return seen.staleDismissedFor == ref ? nil : .stale(days: days, key: ref)
        }
        if let last = status.lastImportAt, status.newViews > 0, seen.seenImport != last {
            return .imported(views: status.newViews, pending: status.pending, key: last)
        }
        return nil
    }

    public var title: String {
        switch self {
        case .imported: return "New YouTube data imported"
        case .stale: return "No new YouTube export yet"
        }
    }

    public var detail: String {
        switch self {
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

/// The Worker's import record, for the phone.
public enum YouTubeImportStatusClient {
    public static func fetch(_ api: APIClient) async throws -> YouTubeImportStatus {
        try await api.get("youtube/import-status")
    }
}
