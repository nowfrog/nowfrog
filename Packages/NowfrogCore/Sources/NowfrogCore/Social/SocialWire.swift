import Foundation

/// BufferBuddy timestamps: ISO 8601 UTC with or without milliseconds (the first version mixed both).
public enum SocialDates {
    public static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    /// The format the server stores: `2026-04-26T09:00:00.000Z`.
    public static func format(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}

/// Decodes what the server sends (snake_case keys); tolerant of the first version's JSON-in-a-string columns.
enum SocialWire {
    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    struct Draft: Decodable {
        var id: Int
        var clientId: String?
        var text: String
        var channelId: String?
        var channelName: String?
        var channelService: String?
        var tags: [String]
        var media: [SocialMedia]
        var scheduledAt: String?
        var platformMetadata: SocialMetadata
        var createdAt: String
        var updatedAt: String?
        var postedAt: String?
        var publishedAt: String?
        var bufferPostId: String?
        var status: String
        var lastError: String?
        var attempts: Int

        enum CodingKeys: String, CodingKey {
            case id, clientId, text, channelId, channelName, channelService, tags, media, scheduledAt, platformMetadata
            case createdAt, updatedAt, postedAt, publishedAt, bufferPostId, status, lastError, attempts
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            clientId = try c.decodeIfPresent(String.self, forKey: .clientId)
            text = try c.decode(String.self, forKey: .text)
            channelId = try c.decodeIfPresent(String.self, forKey: .channelId)
            channelName = try c.decodeIfPresent(String.self, forKey: .channelName)
            channelService = try c.decodeIfPresent(String.self, forKey: .channelService)
            if let list = try? c.decode([String].self, forKey: .tags) {
                tags = list
            } else {
                let csv = (try? c.decodeIfPresent(String.self, forKey: .tags)) ?? nil
                tags = (csv ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            media = Self.decodeEmbedded([SocialMedia].self, c, .media) ?? []
            platformMetadata = Self.decodeEmbedded(SocialMetadata.self, c, .platformMetadata) ?? [:]
            scheduledAt = try c.decodeIfPresent(String.self, forKey: .scheduledAt)
            createdAt = try c.decode(String.self, forKey: .createdAt)
            updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
            postedAt = try c.decodeIfPresent(String.self, forKey: .postedAt)
            publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
            bufferPostId = try c.decodeIfPresent(String.self, forKey: .bufferPostId)
            status = (try c.decodeIfPresent(String.self, forKey: .status)) ?? "pending"
            lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
            attempts = (try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? 0
        }

        /// A value stored as JSON, or as a JSON string (first version), or as a JSON string of a JSON string (seen in real data).
        static func decodeEmbedded<T: Decodable>(_ type: T.Type, _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> T? {
            if let v = try? c.decode(T.self, forKey: key) { return v }
            guard var text = try? c.decode(String.self, forKey: key) else { return nil }
            for _ in 0..<2 {
                let data = Data(text.utf8)
                if let v = try? JSONDecoder().decode(T.self, from: data) { return v }
                guard let inner = try? JSONDecoder().decode(String.self, from: data) else { return nil }
                text = inner
            }
            return nil
        }

        var model: SocialDraft {
            SocialDraft(serverId: id, clientId: clientId, text: text, channelId: channelId, channelName: channelName,
                        channelService: channelService, tags: tags, media: media, scheduledAt: SocialDates.parse(scheduledAt),
                        platformMetadata: platformMetadata, createdAt: SocialDates.parse(createdAt) ?? Date(timeIntervalSince1970: 0),
                        updatedAt: SocialDates.parse(updatedAt), postedAt: SocialDates.parse(postedAt),
                        publishedAt: SocialDates.parse(publishedAt), bufferPostId: bufferPostId,
                        status: SocialDraftStatus(rawValue: status), lastError: lastError, attempts: attempts)
        }
    }

    struct DraftPage: Decodable {
        var drafts: [Draft]
        var total: Int
        var page: Int
        var totalPages: Int?
    }

    struct FillSnapshot: Decodable {
        var at: String?
        var filled: Int?
        var failed: Int?
        var queueSize: Int?
        var slots: Int?
        var reason: String?
        var error: String?

        var model: SocialFillSnapshot {
            SocialFillSnapshot(at: SocialDates.parse(at), filled: filled ?? 0, failed: failed ?? 0, queueSize: queueSize, slots: slots,
                               reason: reason, error: error)
        }
    }

    struct Channel: Decodable {
        var id: String
        var service: String?
        var name: String?
        var displayName: String?
        var avatar: String?
        var channelType: String?
        var descriptor: String?
        var label: String?
        var kind: String?
        var schedulingType: String?
        var schedulingTypeOverride: String?
        var fillerEnabled: Bool?
        var maxQueue: Int?
        var isQueuePaused: Bool?
        var isDisconnected: Bool?
        var isLocked: Bool?
        var retiredAt: String?
        var missingSince: String?
        var lastSyncedAt: String?
        var lastFill: FillSnapshot?
        var counts: SocialCounts?

        func model(defaultMaxQueue: Int = 10) -> SocialChannel {
            SocialChannel(id: id, service: service ?? "", name: name ?? "", displayName: displayName, avatar: avatar,
                          channelType: channelType, descriptor: descriptor, label: label, kind: kind,
                          schedulingType: schedulingType.flatMap(SocialSchedulingType.init(rawValue:)),
                          schedulingTypeOverride: schedulingTypeOverride.flatMap(SocialSchedulingType.init(rawValue:)),
                          fillerEnabled: fillerEnabled ?? true, maxQueue: maxQueue ?? defaultMaxQueue,
                          isQueuePaused: isQueuePaused ?? false, isDisconnected: isDisconnected ?? false,
                          isLocked: isLocked, retiredAt: SocialDates.parse(retiredAt), missingSince: SocialDates.parse(missingSince),
                          lastSyncedAt: SocialDates.parse(lastSyncedAt), lastFill: lastFill?.model, counts: counts ?? SocialCounts())
        }
    }

    struct State: Decodable {
        var api: Int
        var organizationId: String?
        var activeChannelId: String?
        var dailyCronEnabled: Bool
        var cronHourUtc: Int?
        var lastFillAt: String?
        var plan: SocialPlan?
        var organizations: [SocialOrganization]?
        var channels: [Channel]

        var model: SocialState {
            SocialState(api: api, organizationId: organizationId, activeChannelId: activeChannelId, dailyCronEnabled: dailyCronEnabled,
                        cronHourUtc: cronHourUtc ?? 8, lastFillAt: SocialDates.parse(lastFillAt), plan: plan ?? .free,
                        organizations: organizations ?? [], channels: channels.map { $0.model() })
        }
    }

    struct LogEntry: Decodable {
        var id: Int
        var action: String
        var details: String?
        var createdAt: String
        var channelId: String?
        var draftId: Int?

        var model: SocialLogEntry {
            SocialLogEntry(id: id, action: action, details: details ?? "", createdAt: SocialDates.parse(createdAt) ?? Date(timeIntervalSince1970: 0),
                           channelId: channelId, draftId: draftId)
        }
    }

    // First version (single channel).

    struct LegacyConfig: Decodable {
        var organizationId: String?
        var activeChannelId: String?
        var dailyCronEnabled: String?
        var maxQueueSize: String?
    }

    struct LegacySaved: Decodable {
        var organizations: [SocialOrganization]
        var channels: [Channel]
    }

    struct LegacyStats: Decodable {
        var queueSize: Int?
        var maxQueue: Int?
        var slotsAvailable: Int?

        enum CodingKeys: String, CodingKey { case queueSize, maxQueue, slotsAvailable }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // "-" until the first fill after a cold start (B-12).
            queueSize = try? c.decode(Int.self, forKey: .queueSize)
            maxQueue = try? c.decode(Int.self, forKey: .maxQueue)
            slotsAvailable = try? c.decode(Int.self, forKey: .slotsAvailable)
        }
    }

    struct LegacyFill: Decodable {
        var filled: Int
        var reason: String?
        var queueSize: Int?
        var slotsAvailable: Int?
        var error: String?
    }

    struct Upload: Decodable {
        var url: String
        var type: SocialMediaKind
    }
}
