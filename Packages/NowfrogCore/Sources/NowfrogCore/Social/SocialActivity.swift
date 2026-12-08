import Foundation

extension ActivityKind {
    /// A post was handed to Buffer (by a fill, or "Send now").
    public static let queued = ActivityKind(rawValue: "queued")
    /// A post went out on its network.
    public static let published = ActivityKind(rawValue: "published")
}

/// Turns what the server reports into activity events, once each (design §6b), including history from before the app.
public enum SocialActivityPlanner {
    public struct Plan: Equatable, Sendable {
        public var events: [ActivityEvent]
        /// Keys to remember so the same event is never written twice.
        public var keys: Set<String>
    }

    /// `recorded` holds the keys already written ("queued:<id>", "published:<id>").
    /// A post counts as published when Buffer said so, or when it was queued with a date that has passed.
    public static func plan(drafts: [SocialDraft], recorded: Set<String>, now: Date) -> Plan {
        var events: [ActivityEvent] = []
        var keys: Set<String> = []
        for d in drafts {
            guard let id = d.serverId else { continue }
            let item = String(id)
            if d.status == .queued || d.status == .published, let at = d.postedAt {
                let key = "queued:\(item)"
                if !recorded.contains(key) {
                    keys.insert(key)
                    events.append(ActivityEvent(section: .social, kind: .queued, itemId: item, title: d.title, at: at, value: nil))
                }
            }
            let publishedAt: Date? = d.status == .published ? (d.publishedAt ?? d.scheduledAt ?? d.postedAt)
                : (d.status == .queued ? d.scheduledAt.flatMap { $0 <= now ? $0 : nil } : nil)
            if let at = publishedAt {
                let key = "published:\(item)"
                if !recorded.contains(key) {
                    keys.insert(key)
                    events.append(ActivityEvent(section: .social, kind: .published, itemId: item, title: d.title, at: at, value: nil))
                }
            }
        }
        return Plan(events: events.sorted { $0.at < $1.at }, keys: keys)
    }
}

public enum SocialSearch {
    public static func statusLabel(_ d: SocialDraft, now: Date) -> String {
        switch d.status {
        case .published: return "Published"
        case .queued: return SocialQueries.list(of: d, now: now) == .archive ? "Sent" : "In Buffer"
        case .sending: return "Sending"
        case .failed: return "Failed"
        default: return SocialQueries.list(of: d, now: now) == .overdue ? "Overdue" : "Pending"
        }
    }

    /// One search entry per post: title = first line, subtitle = channel · status, body = full text and tags.
    public static func items(_ snapshot: SocialSnapshot, now: Date) -> [SearchItem] {
        snapshot.drafts.map { d in
            let channel = snapshot.state.channel(d.channelId)?.title ?? d.channelName ?? "Default channel"
            return SearchItem(id: "social:\(d.ref)", section: .social, title: d.title,
                              subtitle: "\(channel) · \(statusLabel(d, now: now))",
                              body: d.text + " " + d.tags.map { "#\($0)" }.joined(separator: " "),
                              date: d.scheduledAt ?? d.createdAt)
        }
    }
}
