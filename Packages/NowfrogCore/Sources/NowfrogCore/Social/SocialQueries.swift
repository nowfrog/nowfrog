import Foundation

/// The lists of the Queue section, with the server's definitions (B-2 fixed).
public enum SocialList: String, CaseIterable, Sendable {
    /// Waiting: in the pool, being sent, or in Buffer with a date still ahead (or no date).
    case upcoming
    /// Unsent with a date that passed: needs a new date, a retry or a delete.
    case overdue
    /// In Buffer with a past date, or published: history.
    case archive
    case all

    public var title: String {
        switch self {
        case .upcoming: return "Upcoming"
        case .overdue: return "Overdue"
        case .archive: return "Archive"
        case .all: return "All"
        }
    }
}

/// The web app's four sort orders.
public enum SocialSort: String, CaseIterable, Sendable {
    case scheduleAsc, scheduleDesc, newest, oldest

    public var title: String {
        switch self {
        case .scheduleAsc: return "Scheduled ↑"
        case .scheduleDesc: return "Scheduled ↓"
        case .newest: return "Newest"
        case .oldest: return "Oldest"
        }
    }
}

public enum SocialQueries {
    public static func list(of d: SocialDraft, now: Date) -> SocialList {
        if d.status == .published { return .archive }
        if d.status == .queued, let at = d.scheduledAt, at <= now { return .archive }
        if d.status.isUnsent, let at = d.scheduledAt, at <= now { return .overdue }
        return .upcoming
    }

    /// Drafts saved without a channel belong to the default channel (the server does the same).
    public static func channelId(of d: SocialDraft, defaultChannel: String?) -> String? {
        d.channelId ?? defaultChannel
    }

    public static func filter(_ drafts: [SocialDraft], list: SocialList, channel: String?, defaultChannel: String?,
                              status: SocialDraftStatus? = nil, query: String = "", now: Date) -> [SocialDraft] {
        let q = query.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return drafts.filter { d in
            if list != .all && Self.list(of: d, now: now) != list { return false }
            if let channel, channelId(of: d, defaultChannel: defaultChannel) != channel { return false }
            if let status, d.status != status { return false }
            if !q.isEmpty {
                let hay = (d.text + " " + d.tags.joined(separator: " ")).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    public static func sort(_ drafts: [SocialDraft], by sort: SocialSort) -> [SocialDraft] {
        func key(_ d: SocialDraft) -> Int { d.serverId ?? Int.max }
        switch sort {
        case .newest:
            return drafts.sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : key($0) > key($1) }
        case .oldest:
            return drafts.sorted { $0.createdAt != $1.createdAt ? $0.createdAt < $1.createdAt : key($0) < key($1) }
        case .scheduleAsc, .scheduleDesc:
            let asc = sort == .scheduleAsc
            return drafts.sorted { a, b in
                switch (a.scheduledAt, b.scheduledAt) {
                case (nil, nil): return asc ? a.createdAt < b.createdAt : a.createdAt > b.createdAt
                case (nil, _): return false // undated last, as on the server
                case (_, nil): return true
                case let (x?, y?): return x != y ? (asc ? x < y : x > y) : (asc ? key(a) < key(b) : key(a) > key(b))
                }
            }
        }
    }

    /// Counts per channel computed on the phone (offline, or first version without server counts).
    public static func counts(_ drafts: [SocialDraft], channel: String?, defaultChannel: String?, now: Date) -> SocialCounts {
        var c = SocialCounts()
        for d in drafts where channel == nil || channelId(of: d, defaultChannel: defaultChannel) == channel {
            c.total += 1
            switch d.status {
            case .pending: c.pending += 1
            case .failed: c.failed += 1
            case .queued: c.queued += 1
            case .sending: c.sending += 1
            case .published: c.published += 1
            default: break
            }
            switch list(of: d, now: now) {
            case .overdue: c.overdue += 1
            case .archive: c.archive += 1
            default: break
            }
        }
        return c
    }

    /// The first media of the three newest drafts that have media (the Home carousel), optionally for one channel.
    public static func recentMedia(_ drafts: [SocialDraft], channel: String?, defaultChannel: String?, count: Int = 3) -> [SocialMedia] {
        let withMedia = drafts.filter { !$0.media.isEmpty && (channel == nil || channelId(of: $0, defaultChannel: defaultChannel) == channel) }
        return sort(withMedia, by: .newest).prefix(count).compactMap(\.media.first)
    }

    /// Queue size and free slots for a channel: from the last fill, never a string (B-12).
    public static func queueNumbers(_ ch: SocialChannel) -> (size: Int?, free: Int?) {
        guard let size = ch.lastFill?.queueSize else { return (nil, nil) }
        return (size, max(0, ch.maxQueue - size))
    }
}

/// Dates for a bulk upload: every post joins Buffer's queue, or they are spread from a start date.
public enum SocialBulkSchedule: Equatable, Sendable {
    /// No date: Buffer puts each post in its next free slot.
    case queue
    /// One post every `days` days at the start's time of day (local calendar, DST-safe), starting at `start`.
    case everyDays(start: Date, days: Int)
    /// One post every `hours` hours from `start`.
    case everyHours(start: Date, hours: Int)

    public func dates(count: Int, calendar: Calendar) -> [Date?] {
        switch self {
        case .queue:
            return Array(repeating: nil, count: count)
        case .everyDays(let start, let days):
            let step = max(1, days)
            return (0..<count).map { calendar.date(byAdding: .day, value: $0 * step, to: start) ?? start.addingTimeInterval(Double($0 * step) * 86_400) }
        case .everyHours(let start, let hours):
            let step = max(1, hours)
            return (0..<count).map { start.addingTimeInterval(Double($0 * step) * 3600) }
        }
    }
}
