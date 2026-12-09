import Foundation

// Social › Queue: the native client of BufferBuddy (a draft pool that tops up Buffer's queue, one queue per channel).

public enum SocialMediaKind: String, Codable, Sendable, Hashable {
    case image, video
}

/// A media file already on the BufferBuddy server (public URL Buffer can fetch).
public struct SocialMedia: Codable, Equatable, Hashable, Sendable {
    public var url: String
    public var type: SocialMediaKind
    public var altText: String?

    public init(url: String, type: SocialMediaKind, altText: String? = nil) {
        self.url = url
        self.type = type
        self.altText = altText
    }
}

/// A media file picked on the phone, waiting in the staging folder until it is uploaded (works offline).
public struct SocialLocalMedia: Codable, Equatable, Hashable, Sendable {
    /// File name inside the staging folder.
    public var fileName: String
    public var type: SocialMediaKind
    public var mimeType: String
    public var altText: String?

    public init(fileName: String, type: SocialMediaKind, mimeType: String, altText: String? = nil) {
        self.fileName = fileName
        self.type = type
        self.mimeType = mimeType
        self.altText = altText
    }
}

/// One media entry of a post being written: already uploaded, or still on the phone.
public enum SocialMediaItem: Codable, Equatable, Hashable, Sendable {
    case remote(SocialMedia)
    case local(SocialLocalMedia)

    public var kind: SocialMediaKind {
        switch self {
        case .remote(let m): return m.type
        case .local(let m): return m.type
        }
    }
}

/// `pending` (in the pool), `sending` (claimed by a fill), `queued` (handed to Buffer), `failed`, `published`.
public struct SocialDraftStatus: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let pending = SocialDraftStatus(rawValue: "pending")
    public static let sending = SocialDraftStatus(rawValue: "sending")
    public static let queued = SocialDraftStatus(rawValue: "queued")
    public static let failed = SocialDraftStatus(rawValue: "failed")
    public static let published = SocialDraftStatus(rawValue: "published")

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// Not yet in Buffer: can be edited, retried, sent now, moved.
    public var isUnsent: Bool { self == .pending || self == .failed }
}

public typealias SocialMetadata = [String: [String: JSONValue]]

public struct SocialDraft: Codable, Equatable, Sendable, Identifiable {
    /// Server id; nil while the post exists only on the phone.
    public var serverId: Int?
    /// Set by the phone when it creates a post, so an offline creation is never duplicated and can be addressed early.
    public var clientId: String?
    public var text: String
    public var channelId: String?
    public var channelName: String?
    public var channelService: String?
    public var tags: [String]
    public var media: [SocialMedia]
    /// Files picked on the phone and not uploaded yet.
    public var localMedia: [SocialLocalMedia]
    public var scheduledAt: Date?
    public var platformMetadata: SocialMetadata
    public var createdAt: Date
    public var updatedAt: Date?
    /// When BufferBuddy handed it to Buffer.
    public var postedAt: Date?
    /// When Buffer published it (BufferBuddy 2 only).
    public var publishedAt: Date?
    public var bufferPostId: String?
    public var status: SocialDraftStatus
    public var lastError: String?
    public var attempts: Int
    /// Changed on the phone and not confirmed by the server yet.
    public var syncPending: Bool

    public init(serverId: Int? = nil, clientId: String? = nil, text: String, channelId: String? = nil, channelName: String? = nil,
                channelService: String? = nil, tags: [String] = [], media: [SocialMedia] = [], localMedia: [SocialLocalMedia] = [],
                scheduledAt: Date? = nil, platformMetadata: SocialMetadata = [:], createdAt: Date, updatedAt: Date? = nil,
                postedAt: Date? = nil, publishedAt: Date? = nil, bufferPostId: String? = nil, status: SocialDraftStatus = .pending,
                lastError: String? = nil, attempts: Int = 0, syncPending: Bool = false) {
        self.serverId = serverId
        self.clientId = clientId
        self.text = text
        self.channelId = channelId
        self.channelName = channelName
        self.channelService = channelService
        self.tags = tags
        self.media = media
        self.localMedia = localMedia
        self.scheduledAt = scheduledAt
        self.platformMetadata = platformMetadata
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.postedAt = postedAt
        self.publishedAt = publishedAt
        self.bufferPostId = bufferPostId
        self.status = status
        self.lastError = lastError
        self.attempts = attempts
        self.syncPending = syncPending
    }

    /// The server's way to address a post: `123`, or `c-<uuid>` before the phone knows the id.
    public var ref: String { serverId.map(String.init) ?? "c-\(clientId ?? "")" }
    public var id: String { ref }

    /// First line, for lists and search.
    public var title: String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Untitled post" : String(trimmed.prefix(120))
    }

    /// True when `ref` names this post (by server id or by client id).
    public func matches(_ ref: String) -> Bool {
        if let serverId, ref == String(serverId) { return true }
        if let clientId, ref == "c-\(clientId)" { return true }
        return false
    }
}

public struct SocialCounts: Codable, Equatable, Sendable {
    public var pending = 0
    public var failed = 0
    public var queued = 0
    public var sending = 0
    public var published = 0
    public var overdue = 0
    public var archive = 0
    public var total = 0

    public init() {}
}

/// The last fill of one channel, as the server stored it.
public struct SocialFillSnapshot: Codable, Equatable, Sendable {
    public var at: Date?
    public var filled: Int
    public var failed: Int
    public var queueSize: Int?
    public var slots: Int?
    public var reason: String?
    public var error: String?

    public init(at: Date?, filled: Int, failed: Int, queueSize: Int?, slots: Int?, reason: String? = nil, error: String? = nil) {
        self.at = at
        self.filled = filled
        self.failed = failed
        self.queueSize = queueSize
        self.slots = slots
        self.reason = reason
        self.error = error
    }
}

public enum SocialSchedulingType: String, Codable, Sendable, CaseIterable {
    /// Buffer publishes by itself.
    case automatic
    /// Buffer sends a reminder to its mobile app and the owner publishes by hand (Instagram without a Facebook Page).
    case notification
}

public struct SocialChannel: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var service: String
    public var name: String
    public var displayName: String?
    public var avatar: String?
    /// Buffer's channel type: profile, page, business, account…
    public var channelType: String?
    public var descriptor: String?
    /// The owner's own name for the channel.
    public var label: String?
    /// personal, page, business, creator (the owner's choice).
    public var kind: String?
    public var schedulingType: SocialSchedulingType
    /// The owner's explicit choice; nil = decided from service and type.
    public var schedulingTypeOverride: SocialSchedulingType?
    public var fillerEnabled: Bool
    public var maxQueue: Int
    public var isQueuePaused: Bool
    public var isDisconnected: Bool
    /// Buffer locked the channel (more channels than the plan allows): it can't be used for posting. nil = not reported.
    public var isLocked: Bool?
    public var retiredAt: Date?
    public var missingSince: Date?
    public var lastSyncedAt: Date?
    public var lastFill: SocialFillSnapshot?
    public var counts: SocialCounts

    public init(id: String, service: String, name: String, displayName: String? = nil, avatar: String? = nil, channelType: String? = nil,
                descriptor: String? = nil, label: String? = nil, kind: String? = nil, schedulingType: SocialSchedulingType? = nil,
                schedulingTypeOverride: SocialSchedulingType? = nil, fillerEnabled: Bool = true, maxQueue: Int = 10,
                isQueuePaused: Bool = false, isDisconnected: Bool = false, isLocked: Bool? = nil, retiredAt: Date? = nil,
                missingSince: Date? = nil, lastSyncedAt: Date? = nil, lastFill: SocialFillSnapshot? = nil,
                counts: SocialCounts = SocialCounts()) {
        self.id = id
        self.service = service
        self.name = name
        self.displayName = displayName
        self.avatar = avatar
        self.channelType = channelType
        self.descriptor = descriptor
        self.label = label
        self.kind = kind
        self.schedulingTypeOverride = schedulingTypeOverride
        self.schedulingType = schedulingType ?? schedulingTypeOverride
            ?? SocialChannel.defaultSchedulingType(service: service, channelType: channelType)
        self.fillerEnabled = fillerEnabled
        self.maxQueue = maxQueue
        self.isQueuePaused = isQueuePaused
        self.isDisconnected = isDisconnected
        self.isLocked = isLocked
        self.retiredAt = retiredAt
        self.missingSince = missingSince
        self.lastSyncedAt = lastSyncedAt
        self.lastFill = lastFill
        self.counts = counts
    }

    /// Same rule as the server: Instagram that is not a Business account (linked to a Facebook Page) goes by reminder.
    public static func defaultSchedulingType(service: String, channelType: String?) -> SocialSchedulingType {
        service == "instagram" && channelType != "business" ? .notification : .automatic
    }

    public var title: String {
        if let label, !label.isEmpty { return label }
        if let displayName, !displayName.isEmpty { return displayName }
        return name.isEmpty ? id : name
    }

    public var isRetired: Bool { retiredAt != nil }

    /// What is wrong with this channel on Buffer's side, for its card and row; nil = nothing (or retired: history only).
    /// Each channel carries its own problem, so one refused channel never turns into an error for the others.
    public var problem: String? {
        if isRetired { return nil }
        if missingSince != nil { return "Buffer no longer lists this channel." }
        if isLocked == true { return "Locked by Buffer: your plan allows fewer channels. Unlock it or remove another channel in Buffer." }
        if isDisconnected { return "Buffer lost the connection: reconnect the channel in Buffer." }
        guard let fill = lastFill else { return nil }
        if fill.reason == "no_access" || (fill.error.map(SocialChannel.isAccessError) ?? false) {
            return "Buffer refuses access to this channel. It may be locked by your plan's channel limit or belong to another organisation: check it in Buffer › Channels, then Refresh from Buffer."
        }
        if fill.reason == "locked" { return "Locked by Buffer: your plan allows fewer channels. Unlock it or remove another channel in Buffer." }
        if fill.reason == "error" || fill.reason == "limit_reached" {
            return "Last fill failed: \(fill.error ?? "unknown error")"
        }
        return nil
    }

    /// Buffer's answer when the API key may not use a channel ("Actor can not access the specified channels").
    static func isAccessError(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("can not access") || m.contains("cannot access")
    }
    /// Can receive new posts.
    public var isActive: Bool { retiredAt == nil && missingSince == nil }
    public var rules: SocialServiceRules { SocialServiceRules.for(service) }
}

public struct SocialOrganization: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct SocialPlan: Codable, Equatable, Sendable {
    public var name: String
    public var maxChannels: Int?
    public var maxQueuePerChannel: Int

    public init(name: String, maxChannels: Int?, maxQueuePerChannel: Int) {
        self.name = name
        self.maxChannels = maxChannels
        self.maxQueuePerChannel = maxQueuePerChannel
    }

    /// Buffer's free plan (the owner's): 3 channels, 10 scheduled posts per channel.
    public static let free = SocialPlan(name: "free", maxChannels: 3, maxQueuePerChannel: 10)
}

/// Everything the Home screen needs, in one value.
public struct SocialState: Codable, Equatable, Sendable {
    /// 2 = BufferBuddy 2 (multi-channel API); 1 = the first version (single active channel).
    public var api: Int
    public var organizationId: String?
    public var activeChannelId: String?
    public var dailyCronEnabled: Bool
    public var cronHourUtc: Int
    public var lastFillAt: Date?
    public var plan: SocialPlan
    public var organizations: [SocialOrganization]
    public var channels: [SocialChannel]

    public init(api: Int, organizationId: String? = nil, activeChannelId: String? = nil, dailyCronEnabled: Bool = false,
                cronHourUtc: Int = 8, lastFillAt: Date? = nil, plan: SocialPlan = .free, organizations: [SocialOrganization] = [],
                channels: [SocialChannel] = []) {
        self.api = api
        self.organizationId = organizationId
        self.activeChannelId = activeChannelId
        self.dailyCronEnabled = dailyCronEnabled
        self.cronHourUtc = cronHourUtc
        self.lastFillAt = lastFillAt
        self.plan = plan
        self.organizations = organizations
        self.channels = channels
    }

    public static let empty = SocialState(api: 2)

    public func channel(_ id: String?) -> SocialChannel? {
        guard let id else { return nil }
        return channels.first { $0.id == id }
    }

    /// Channels that can receive posts, in the server's order.
    public var activeChannels: [SocialChannel] { channels.filter(\.isActive) }
    public var retiredChannels: [SocialChannel] { channels.filter { !$0.isActive } }

    /// One line for Settings › Connections when channels in use need attention (the server itself answered fine).
    public var channelWarning: String? {
        let bad = channels.filter { $0.isActive && $0.problem != nil }
        guard let first = bad.first else { return nil }
        return bad.count == 1 ? "Buffer: \(first.title) needs attention" : "Buffer: \(bad.count) channels need attention"
    }

    /// Buffer's channel limit is exceeded (shown as a warning).
    public var overChannelLimit: Bool {
        guard let max = plan.maxChannels else { return false }
        return channels.filter { $0.missingSince == nil && $0.retiredAt == nil }.count > max
    }
}

/// One row of the server's activity log.
public struct SocialLogEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var action: String
    public var details: String
    public var createdAt: Date
    public var channelId: String?
    public var draftId: Int?

    public init(id: Int, action: String, details: String, createdAt: Date, channelId: String? = nil, draftId: Int? = nil) {
        self.id = id
        self.action = action
        self.details = details
        self.createdAt = createdAt
        self.channelId = channelId
        self.draftId = draftId
    }
}

/// The answer of "Check & fill", per channel.
public struct SocialFillRun: Codable, Equatable, Sendable {
    public struct Channel: Codable, Equatable, Sendable {
        public var channelId: String
        public var channelName: String
        public var filled: Int
        public var failed: Int
        public var queueSize: Int?
        public var slots: Int?
        public var reason: String?
        public var error: String?

        public init(channelId: String, channelName: String, filled: Int, failed: Int, queueSize: Int?, slots: Int?,
                    reason: String? = nil, error: String? = nil) {
            self.channelId = channelId
            self.channelName = channelName
            self.filled = filled
            self.failed = failed
            self.queueSize = queueSize
            self.slots = slots
            self.reason = reason
            self.error = error
        }
    }

    public var channels: [Channel]
    public var stopped: String?
    public var locked: Bool?
    public var notConfigured: Bool?

    public init(channels: [Channel], stopped: String? = nil, locked: Bool? = nil, notConfigured: Bool? = nil) {
        self.channels = channels
        self.stopped = stopped
        self.locked = locked
        self.notConfigured = notConfigured
    }

    /// One line for a toast, like the web app's ("Queued 3 posts!", "Queue is already full!").
    public var summary: String {
        if notConfigured == true { return "Configure Buffer first!" }
        if locked == true { return "A fill is already running. Try again in a minute." }
        let filled = channels.reduce(0) { $0 + $1.filled }
        let failed = channels.reduce(0) { $0 + $1.failed }
        var parts: [String] = []
        if filled > 0 { parts.append("Queued \(filled) post\(filled == 1 ? "" : "s")!") }
        if failed > 0 { parts.append("\(failed) failed") }
        if stopped == "rate_limited" { parts.append("Buffer's rate limit reached, the rest waits") }
        if stopped == "unavailable" { parts.append("Buffer is unreachable, the rest waits") }
        if parts.isEmpty {
            if channels.isEmpty { return "No channel to fill." }
            // Channels with a problem speak on their own card; the headline is about the others.
            let fine = channels.filter { !Self.needsAttention($0) }
            if fine.isEmpty { return "Nothing was sent." }
            if fine.allSatisfy({ $0.reason == "queue_full" }) { return "Queue is already full!" }
            if fine.allSatisfy({ ["no_drafts", "queue_full", "filler_off", "paused"].contains($0.reason ?? "") }) {
                return "No drafts available!"
            }
            return "Nothing to send."
        }
        return parts.joined(separator: " · ")
    }

    /// Channels whose problem is shown on their card (not in the alert).
    public var attention: [Channel] { channels.filter(Self.needsAttention) }

    /// The alert after "Check & fill": one line, never a per-channel list.
    public var notice: String {
        let n = attention.count
        guard n > 0, notConfigured != true, locked != true else { return summary }
        return summary + (n == 1 ? " · 1 channel needs attention (see its card)" : " · \(n) channels need attention (see their cards)")
    }

    static func needsAttention(_ c: Channel) -> Bool {
        ["error", "no_access", "locked", "disconnected", "limit_reached"].contains(c.reason ?? "")
    }
}
