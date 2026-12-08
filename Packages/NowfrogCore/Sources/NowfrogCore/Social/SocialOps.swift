import Foundation

/// A new post written on the phone (compose, bulk upload, Shortcuts).
public struct SocialDraftInput: Codable, Equatable, Sendable {
    public var clientId: String
    public var text: String
    public var channelId: String
    public var tags: [String]
    public var media: [SocialMediaItem]
    public var scheduledAt: Date?
    public var platformMetadata: SocialMetadata

    public init(clientId: String = UUID().uuidString.lowercased(), text: String, channelId: String, tags: [String] = [],
                media: [SocialMediaItem] = [], scheduledAt: Date? = nil, platformMetadata: SocialMetadata = [:]) {
        self.clientId = clientId
        self.text = text
        self.channelId = channelId
        self.tags = tags
        self.media = media
        self.scheduledAt = scheduledAt
        self.platformMetadata = platformMetadata
    }
}

/// An edit: only the fields that are set change.
public struct SocialDraftPatch: Codable, Equatable, Sendable {
    public var text: String?
    public var tags: [String]?
    public var media: [SocialMediaItem]?
    /// When true, `scheduledAt` is applied (nil = no date).
    public var setSchedule: Bool
    public var scheduledAt: Date?
    public var platformMetadata: SocialMetadata?
    public var channelId: String?

    public init(text: String? = nil, tags: [String]? = nil, media: [SocialMediaItem]? = nil, setSchedule: Bool = false,
                scheduledAt: Date? = nil, platformMetadata: SocialMetadata? = nil, channelId: String? = nil) {
        self.text = text
        self.tags = tags
        self.media = media
        self.setSchedule = setSchedule
        self.scheduledAt = scheduledAt
        self.platformMetadata = platformMetadata
        self.channelId = channelId
    }
}

public struct SocialChannelPatch: Codable, Equatable, Sendable {
    public var label: String??
    public var kind: String??
    public var schedulingType: SocialSchedulingType??
    public var fillerEnabled: Bool?
    public var maxQueue: Int?

    public init(label: String?? = nil, kind: String?? = nil, schedulingType: SocialSchedulingType?? = nil,
                fillerEnabled: Bool? = nil, maxQueue: Int? = nil) {
        self.label = label
        self.kind = kind
        self.schedulingType = schedulingType
        self.fillerEnabled = fillerEnabled
        self.maxQueue = maxQueue
    }

    // Double optionals: absent = unchanged, null = cleared.
    enum CodingKeys: String, CodingKey { case label, kind, schedulingType, fillerEnabled, maxQueue }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func dbl<T: Decodable>(_ key: CodingKeys, _ t: T.Type) throws -> T?? {
            guard c.contains(key) else { return nil }
            return .some(try c.decodeIfPresent(T.self, forKey: key))
        }
        label = try dbl(.label, String.self)
        kind = try dbl(.kind, String.self)
        schedulingType = try dbl(.schedulingType, SocialSchedulingType.self)
        fillerEnabled = try c.decodeIfPresent(Bool.self, forKey: .fillerEnabled)
        maxQueue = try c.decodeIfPresent(Int.self, forKey: .maxQueue)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if let label { if let v = label { try c.encode(v, forKey: .label) } else { try c.encodeNil(forKey: .label) } }
        if let kind { if let v = kind { try c.encode(v, forKey: .kind) } else { try c.encodeNil(forKey: .kind) } }
        if let schedulingType {
            if let v = schedulingType { try c.encode(v, forKey: .schedulingType) } else { try c.encodeNil(forKey: .schedulingType) }
        }
        try c.encodeIfPresent(fillerEnabled, forKey: .fillerEnabled)
        try c.encodeIfPresent(maxQueue, forKey: .maxQueue)
    }
}

public struct SocialConfigPatch: Codable, Equatable, Sendable {
    public var organizationId: String?
    public var activeChannelId: String?
    public var dailyCronEnabled: Bool?
    public var cronHourUtc: Int?

    public init(organizationId: String? = nil, activeChannelId: String? = nil, dailyCronEnabled: Bool? = nil, cronHourUtc: Int? = nil) {
        self.organizationId = organizationId
        self.activeChannelId = activeChannelId
        self.dailyCronEnabled = dailyCronEnabled
        self.cronHourUtc = cronHourUtc
    }
}

/// What happens to a retired channel's unsent posts.
public enum SocialRetireMode: String, Codable, Sendable, CaseIterable {
    /// Stay, read-only, never sent.
    case keep
    /// Go to another channel.
    case move
    /// Deleted with their media.
    case delete
}

/// A change made on the phone, queued until the server has it (offline-safe).
public enum SocialOp: Codable, Equatable, Sendable {
    case create(SocialDraftInput)
    case update(ref: String, patch: SocialDraftPatch)
    case delete(ref: String)
    case retry(ref: String, setSchedule: Bool, scheduledAt: Date?)
    case unqueue(ref: String)
    case duplicate(ref: String, clientId: String, channelId: String?)
    case move(refs: [String], channelId: String)
    case channel(id: String, patch: SocialChannelPatch)
    case retire(id: String, unsent: SocialRetireMode, to: String?)
    case restore(id: String)
    case config(SocialConfigPatch)
    case clearArchive(channelId: String?)

    /// `PendingChange.kind`, shown in Settings when the server refuses a change.
    public var kind: String {
        switch self {
        case .create: return "social.post.create"
        case .update: return "social.post.edit"
        case .delete: return "social.post.delete"
        case .retry: return "social.post.retry"
        case .unqueue: return "social.post.unqueue"
        case .duplicate: return "social.post.duplicate"
        case .move: return "social.post.move"
        case .channel: return "social.channel.edit"
        case .retire: return "social.channel.retire"
        case .restore: return "social.channel.restore"
        case .config: return "social.settings"
        case .clearArchive: return "social.archive.clear"
        }
    }

    /// Staged files this change still needs to upload.
    public var localMedia: [SocialLocalMedia] {
        let items: [SocialMediaItem]
        switch self {
        case .create(let input): items = input.media
        case .update(_, let patch): items = patch.media ?? []
        default: items = []
        }
        return items.compactMap { if case .local(let m) = $0 { return m } else { return nil } }
    }
}

/// The server's data plus the phone's unsent changes, as the screens show it.
public struct SocialSnapshot: Codable, Equatable, Sendable {
    public var state: SocialState
    public var drafts: [SocialDraft]

    public init(state: SocialState, drafts: [SocialDraft]) {
        self.state = state
        self.drafts = drafts
    }

    public static let empty = SocialSnapshot(state: .empty, drafts: [])
}

/// Applies queued changes on top of the last server copy, the way the server will (optimistic, offline).
public enum SocialReplay {
    public static func apply(_ ops: [SocialOp], to base: SocialSnapshot, idMap: [String: Int] = [:], now: Date) -> SocialSnapshot {
        ops.reduce(base) { apply($1, to: $0, idMap: idMap, now: now) }
    }

    static func index(_ ref: String, in drafts: [SocialDraft], idMap: [String: Int]) -> Int? {
        if let i = drafts.firstIndex(where: { $0.matches(ref) }) { return i }
        if ref.hasPrefix("c-"), let id = idMap[String(ref.dropFirst(2))] {
            return drafts.firstIndex { $0.serverId == id }
        }
        return nil
    }

    static func split(_ items: [SocialMediaItem]) -> ([SocialMedia], [SocialLocalMedia]) {
        var remote: [SocialMedia] = []
        var local: [SocialLocalMedia] = []
        for item in items {
            switch item {
            case .remote(let m): remote.append(m)
            case .local(let m): local.append(m)
            }
        }
        return (remote, local)
    }

    public static func apply(_ op: SocialOp, to base: SocialSnapshot, idMap: [String: Int] = [:], now: Date) -> SocialSnapshot {
        var s = base
        switch op {
        case .create(let input):
            // Already on the server (by client id, or by the id the first version gave it): don't show it twice.
            if s.drafts.contains(where: { $0.clientId == input.clientId }) { return s }
            if let id = idMap[input.clientId], s.drafts.contains(where: { $0.serverId == id }) { return s }
            let ch = s.state.channel(input.channelId)
            let (remote, local) = split(input.media)
            s.drafts.append(SocialDraft(clientId: input.clientId, text: input.text, channelId: input.channelId, channelName: ch?.title,
                                        channelService: ch?.service, tags: SocialCaption.normalizeTags(input.tags), media: remote,
                                        localMedia: local, scheduledAt: input.scheduledAt, platformMetadata: input.platformMetadata,
                                        createdAt: now, status: .pending, syncPending: true))

        case .update(let ref, let patch):
            guard let i = index(ref, in: s.drafts, idMap: idMap) else { return s }
            var d = s.drafts[i]
            if let text = patch.text { d.text = text }
            if let tags = patch.tags { d.tags = SocialCaption.normalizeTags(tags) }
            if let media = patch.media { (d.media, d.localMedia) = split(media) }
            if patch.setSchedule { d.scheduledAt = patch.scheduledAt }
            if let meta = patch.platformMetadata { d.platformMetadata = meta }
            if let id = patch.channelId {
                let ch = s.state.channel(id)
                d.channelId = id
                d.channelName = ch?.title ?? d.channelName
                d.channelService = ch?.service ?? d.channelService
            }
            if d.status == .failed {
                d.status = .pending
                d.lastError = nil
            }
            d.updatedAt = now
            d.syncPending = true
            s.drafts[i] = d

        case .delete(let ref):
            if let i = index(ref, in: s.drafts, idMap: idMap) { s.drafts.remove(at: i) }

        case .retry(let ref, let setSchedule, let scheduledAt):
            guard let i = index(ref, in: s.drafts, idMap: idMap), s.drafts[i].status == .failed else { return s }
            s.drafts[i].status = .pending
            s.drafts[i].lastError = nil
            if setSchedule {
                s.drafts[i].scheduledAt = scheduledAt
            } else if let at = s.drafts[i].scheduledAt, at <= now {
                s.drafts[i].scheduledAt = nil // B-21, as the server does
            }
            s.drafts[i].syncPending = true

        case .unqueue(let ref):
            guard let i = index(ref, in: s.drafts, idMap: idMap), s.drafts[i].status == .queued else { return s }
            s.drafts[i].status = .pending
            s.drafts[i].syncPending = true

        case .duplicate(let ref, let clientId, let channelId):
            guard let i = index(ref, in: s.drafts, idMap: idMap), !s.drafts.contains(where: { $0.clientId == clientId }) else { return s }
            let src = s.drafts[i]
            let target = channelId ?? src.channelId
            let ch = s.state.channel(target)
            s.drafts.append(SocialDraft(clientId: clientId, text: src.text, channelId: target, channelName: ch?.title ?? src.channelName,
                                        channelService: ch?.service ?? src.channelService, tags: src.tags, media: src.media,
                                        localMedia: src.localMedia, platformMetadata: src.platformMetadata, createdAt: now,
                                        status: .pending, syncPending: true))

        case .move(let refs, let channelId):
            let ch = s.state.channel(channelId)
            for ref in refs {
                guard let i = index(ref, in: s.drafts, idMap: idMap), s.drafts[i].status.isUnsent else { continue }
                s.drafts[i].channelId = channelId
                s.drafts[i].channelName = ch?.title ?? s.drafts[i].channelName
                s.drafts[i].channelService = ch?.service ?? s.drafts[i].channelService
                s.drafts[i].status = .pending
                s.drafts[i].lastError = nil
                s.drafts[i].syncPending = true
            }

        case .channel(let id, let patch):
            guard let i = s.state.channels.firstIndex(where: { $0.id == id }) else { return s }
            var ch = s.state.channels[i]
            if let label = patch.label { ch.label = label }
            if let kind = patch.kind { ch.kind = kind }
            if let st = patch.schedulingType {
                ch.schedulingTypeOverride = st
                ch.schedulingType = st ?? SocialChannel.defaultSchedulingType(service: ch.service, channelType: ch.channelType)
            }
            if let on = patch.fillerEnabled { ch.fillerEnabled = on }
            if let max = patch.maxQueue { ch.maxQueue = max }
            s.state.channels[i] = ch
            if let label = patch.label {
                for j in s.drafts.indices where s.drafts[j].channelId == id {
                    s.drafts[j].channelName = label ?? ch.displayName ?? ch.name
                }
            }

        case .retire(let id, let unsent, let to):
            guard let i = s.state.channels.firstIndex(where: { $0.id == id }) else { return s }
            s.state.channels[i].retiredAt = now
            s.state.channels[i].fillerEnabled = false
            let owned: (SocialDraft) -> Bool = { SocialQueries.channelId(of: $0, defaultChannel: base.state.activeChannelId) == id }
            switch unsent {
            case .keep:
                break
            case .delete:
                s.drafts.removeAll { owned($0) && $0.status.isUnsent }
            case .move:
                if let to, let target = s.state.channel(to) {
                    for j in s.drafts.indices where owned(s.drafts[j]) && s.drafts[j].status.isUnsent {
                        s.drafts[j].channelId = to
                        s.drafts[j].channelName = target.title
                        s.drafts[j].channelService = target.service
                        s.drafts[j].status = .pending
                        s.drafts[j].syncPending = true
                    }
                }
            }
            if s.state.activeChannelId == id {
                s.state.activeChannelId = (unsent == .move ? to : nil) ?? s.state.channels.first { $0.isActive && $0.id != id }?.id
            }

        case .restore(let id):
            if let i = s.state.channels.firstIndex(where: { $0.id == id }) { s.state.channels[i].retiredAt = nil }

        case .config(let patch):
            if let org = patch.organizationId { s.state.organizationId = org }
            if let ch = patch.activeChannelId { s.state.activeChannelId = ch }
            if let on = patch.dailyCronEnabled { s.state.dailyCronEnabled = on }
            if let h = patch.cronHourUtc { s.state.cronHourUtc = h }

        case .clearArchive(let channelId):
            let cutoff = now.addingTimeInterval(-3600)
            s.drafts.removeAll { d in
                let inChannel = channelId == nil || SocialQueries.channelId(of: d, defaultChannel: base.state.activeChannelId) == channelId
                guard inChannel else { return false }
                if d.status == .published { return true }
                if d.status == .queued, let at = d.scheduledAt, at <= cutoff { return true }
                return false
            }
        }
        return s
    }
}
