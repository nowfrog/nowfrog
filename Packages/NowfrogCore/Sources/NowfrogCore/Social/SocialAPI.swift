import Foundation

/// BufferBuddy over HTTP. Talks to BufferBuddy 2 (`/api/v2`, multi-channel) and falls back to the first version's
/// routes when the server has not been updated yet (single active channel; some actions need the update).
public struct SocialAPI: Sendable {
    public let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public static let needsUpdate = "This needs BufferBuddy 2 on the server (backend/bufferbuddy/DEPLOY.md)."

    // MARK: Transport

    /// The first version answers some requests with its HTML login page and status 200.
    struct HTMLPage: Error {}

    static func isHTML(_ r: HTTPResponse) -> Bool {
        let type = r.headers.first { $0.key.lowercased() == "content-type" }?.value.lowercased() ?? ""
        if type.contains("text/html") { return true }
        return r.body.prefix(15).starts(with: Data("<!DOCTYPE html".utf8)) || r.body.prefix(15).starts(with: Data("<!doctype html".utf8))
    }

    func call(_ method: String, _ path: String, query: [String: String] = [:], json: JSONValue? = nil) async throws -> Data {
        let body = try json.map { try JSONEncoder().encode($0) }
        let r = try await client.raw(method, path, query: query, body: body,
                                     headers: body == nil ? [:] : ["Content-Type": "application/json"])
        if Self.isHTML(r) { throw HTMLPage() }
        return r.body
    }

    /// A call that must reach a JSON route; the login page means the login is gone.
    func json<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil) async throws -> T {
        do {
            let data = try await call(method, path, query: query, json: body)
            do {
                return try SocialWire.decoder().decode(T.self, from: data)
            } catch {
                throw APIError.decoding(String(describing: error))
            }
        } catch is HTMLPage {
            throw APIError.unauthorized
        }
    }

    // MARK: Login and version

    /// Logs in and returns the token: a per-device token from BufferBuddy 2, else the first version's shared token.
    public static func login(client: APIClient, password: String, deviceName: String) async throws -> String {
        struct Token: Decodable { let token: String }
        let api = SocialAPI(client: client)
        do {
            let t = try await api.json(Token.self, "POST", "api/v2/auth/device",
                                       body: .object(["password": .string(password), "device_name": .string(deviceName)]))
            return t.token
        } catch APIError.unauthorized {
            // Either a wrong password (JSON 401) or the first version's login page: ask the old route, which tells them apart.
        } catch APIError.rejected(let status, _) where status == 404 || status == 405 {
        }
        do {
            return try await api.json(Token.self, "POST", "api/login", body: .object(["password": .string(password)])).token
        } catch APIError.rejected(401, _) {
            throw APIError.unauthorized
        }
    }

    /// 2 when the server has `/api/v2`, 1 for the first version.
    public func version() async throws -> Int {
        struct V: Decodable { let api: Int }
        do {
            let data = try await call("GET", "api/v2/version")
            return (try? JSONDecoder().decode(V.self, from: data).api) ?? 1
        } catch is HTMLPage {
            return 1 // the first version's static-site fallback
        } catch APIError.rejected(let status, _) where status == 404 {
            return 1
        }
    }

    // MARK: Reads

    public func state(version: Int) async throws -> SocialState {
        if version >= 2 { return try await json(SocialWire.State.self, "GET", "api/v2/state").model }
        let config = try await json(SocialWire.LegacyConfig.self, "GET", "api/config")
        let saved = try await json(SocialWire.LegacySaved.self, "GET", "api/saved-channels")
        let stats = try? await json(SocialWire.LegacyStats.self, "GET", "api/stats")
        let maxQueue = Int(config.maxQueueSize ?? "") ?? 10
        let channels = saved.channels.map { c -> SocialChannel in
            var ch = c.model(defaultMaxQueue: maxQueue)
            if c.id == config.activeChannelId, let size = stats?.queueSize {
                ch.lastFill = SocialFillSnapshot(at: nil, filled: 0, failed: 0, queueSize: size, slots: stats?.slotsAvailable)
            }
            // The first version fills only the active channel.
            ch.fillerEnabled = c.id == config.activeChannelId
            return ch
        }
        return SocialState(api: 1, organizationId: config.organizationId, activeChannelId: config.activeChannelId,
                           dailyCronEnabled: config.dailyCronEnabled == "true", cronHourUtc: 8,
                           plan: SocialPlan(name: "free", maxChannels: 3, maxQueuePerChannel: maxQueue),
                           organizations: saved.organizations, channels: channels)
    }

    /// Every draft (paged on BufferBuddy 2).
    public func drafts(version: Int) async throws -> [SocialDraft] {
        if version < 2 { return try await json([SocialWire.Draft].self, "GET", "api/drafts").map(\.model) }
        var out: [SocialDraft] = []
        var page = 1
        while true {
            let p = try await json(SocialWire.DraftPage.self, "GET", "api/v2/drafts",
                                   query: ["page": String(page), "limit": "500", "sort": "created-desc"])
            out += p.drafts.map(\.model)
            if p.drafts.isEmpty || page >= (p.totalPages ?? 1) || page >= 200 { break }
            page += 1
        }
        return out
    }

    public func activity(version: Int, limit: Int = 100) async throws -> [SocialLogEntry] {
        let path = version >= 2 ? "api/v2/activity" : "api/activity"
        return try await json([SocialWire.LogEntry].self, "GET", path, query: ["limit": String(limit)]).map(\.model)
    }

    // MARK: Online-only actions (they need Buffer)

    public func fill(version: Int, channelId: String?) async throws -> SocialFillRun {
        if version >= 2 {
            struct Run: Decodable {
                struct Ch: Decodable {
                    var channelId: String
                    var channelName: String
                    var filled: Int
                    var failed: Int
                    var queueSize: Int?
                    var slots: Int?
                    var reason: String?
                    var error: String?
                }
                var channels: [Ch]
                var stopped: String?
                var locked: Bool?
                var notConfigured: Bool?
            }
            let r = try await json(Run.self, "POST", "api/v2/check-and-fill", query: channelId.map { ["channel_id": $0] } ?? [:])
            return SocialFillRun(channels: r.channels.map {
                .init(channelId: $0.channelId, channelName: $0.channelName, filled: $0.filled, failed: $0.failed,
                      queueSize: $0.queueSize, slots: $0.slots, reason: $0.reason, error: $0.error)
            }, stopped: r.stopped, locked: r.locked, notConfigured: r.notConfigured)
        }
        let r = try await json(SocialWire.LegacyFill.self, "POST", "api/check-and-fill")
        if r.reason == "not_configured" { return SocialFillRun(channels: [], notConfigured: true) }
        return SocialFillRun(channels: [.init(channelId: "", channelName: "Active channel", filled: r.filled, failed: 0,
                                              queueSize: r.queueSize, slots: r.slotsAvailable, reason: r.reason, error: r.error)])
    }

    /// Reloads the channel list from Buffer. Returns the channels and the error when Buffer could not be reached.
    public func refreshChannels(version: Int) async throws -> (channels: [SocialChannel], error: String?) {
        if version >= 2 {
            struct R: Decodable {
                var channels: [SocialWire.Channel]
                var stale: Bool?
                var error: String?
            }
            let r = try await json(R.self, "POST", "api/v2/channels/refresh")
            return (r.channels.map { $0.model() }, r.stale == true ? (r.error ?? "Buffer could not be reached") : nil)
        }
        let list = try await json([SocialWire.Channel].self, "GET", "api/buffer/channels")
        return (list.map { $0.model() }, nil)
    }

    public func organizations() async throws -> [SocialOrganization] {
        try await json([SocialOrganization].self, "GET", "api/buffer/organizations")
    }

    public func sendNow(ref: String, version: Int) async throws -> SocialDraft {
        guard version >= 2 else { throw APIError.rejected(status: 400, message: Self.needsUpdate) }
        return try await json(SocialWire.Draft.self, "POST", "api/v2/drafts/\(PathEncoding.encodeSegments(ref))/send-now",
                              body: .object([:])).model
    }

    public func syncStatus(version: Int) async throws {
        guard version >= 2 else { return }
        _ = try await call("POST", "api/v2/sync-status")
    }

    public func setPlan(_ plan: String, version: Int) async throws {
        guard version >= 2 else { throw APIError.rejected(status: 400, message: Self.needsUpdate) }
        _ = try await call("POST", "api/v2/config", json: .object(["buffer_plan": .string(plan)]))
    }

    /// Removes an uploaded file no post uses (BufferBuddy 2; ignored on the first version).
    public func deleteUpload(url: String, version: Int) async throws {
        guard version >= 2 else { return }
        _ = try await call("DELETE", "api/v2/media", query: ["url": url])
    }

    // MARK: Writes (queued)

    static func mediaJSON(_ m: [SocialMedia]) -> JSONValue {
        .array(m.map { item in
            var o: [String: JSONValue] = ["url": .string(item.url), "type": .string(item.type.rawValue)]
            if let alt = item.altText { o["altText"] = .string(alt) }
            return .object(o)
        })
    }

    static func metadataJSON(_ m: SocialMetadata) -> JSONValue {
        .object(m.mapValues { .object($0) })
    }

    static func date(_ d: Date?) -> JSONValue { d.map { .string(SocialDates.format($0)) } ?? .null }

    static func ref(_ r: String) -> String { PathEncoding.encodeSegments(r) }

    /// Sends one queued change. `media` is the change's media with every staged file already uploaded.
    /// `resolve` turns `c-<uuid>` into the server id on the first version (which has no client ids).
    /// `current` is the post as the phone shows it (the first version's PUT needs every field).
    /// Returns the server id of a created post (first version) so later changes can address it.
    @discardableResult
    public func push(_ op: SocialOp, version: Int, media: [SocialMedia]?, resolve: (String) -> String?,
                     current: (String) -> SocialDraft?) async throws -> Int? {
        if version >= 2 { try await pushV2(op, media: media); return nil }
        return try await pushV1(op, media: media, resolve: resolve, current: current)
    }

    private func pushV2(_ op: SocialOp, media: [SocialMedia]?) async throws {
        switch op {
        case .create(let input):
            _ = try await call("POST", "api/v2/drafts", json: .object([
                "client_id": .string(input.clientId),
                "text": .string(input.text),
                "channel_id": .string(input.channelId),
                "tags": .array(input.tags.map(JSONValue.string)),
                "media": Self.mediaJSON(media ?? []),
                "scheduled_at": Self.date(input.scheduledAt),
                "platform_metadata": Self.metadataJSON(input.platformMetadata),
            ]))
        case .update(let ref, let patch):
            var o: [String: JSONValue] = [:]
            if let t = patch.text { o["text"] = .string(t) }
            if let tags = patch.tags { o["tags"] = .array(tags.map(JSONValue.string)) }
            if patch.media != nil { o["media"] = Self.mediaJSON(media ?? []) }
            if patch.setSchedule { o["scheduled_at"] = Self.date(patch.scheduledAt) }
            if let m = patch.platformMetadata { o["platform_metadata"] = Self.metadataJSON(m) }
            if let c = patch.channelId { o["channel_id"] = .string(c) }
            _ = try await call("PATCH", "api/v2/drafts/\(Self.ref(ref))", json: .object(o))
        case .delete(let ref):
            _ = try await call("DELETE", "api/v2/drafts/\(Self.ref(ref))")
        case .retry(let ref, let setSchedule, let at):
            _ = try await call("POST", "api/v2/drafts/\(Self.ref(ref))/retry",
                               json: .object(setSchedule ? ["scheduled_at": Self.date(at)] : [:]))
        case .unqueue(let ref):
            _ = try await call("POST", "api/v2/drafts/\(Self.ref(ref))/unqueue", json: .object([:]))
        case .duplicate(let ref, let clientId, let channelId):
            var o: [String: JSONValue] = ["client_id": .string(clientId)]
            if let channelId { o["channel_id"] = .string(channelId) }
            _ = try await call("POST", "api/v2/drafts/\(Self.ref(ref))/duplicate", json: .object(o))
        case .move(let refs, let channelId):
            _ = try await call("POST", "api/v2/drafts/bulk", json: .object([
                "refs": .array(refs.map(JSONValue.string)), "action": .string("move"), "channel_id": .string(channelId),
            ]))
        case .channel(let id, let patch):
            var o: [String: JSONValue] = [:]
            if let label = patch.label { o["label"] = label.map(JSONValue.string) ?? .null }
            if let kind = patch.kind { o["kind"] = kind.map(JSONValue.string) ?? .null }
            if let st = patch.schedulingType { o["scheduling_type"] = st.map { .string($0.rawValue) } ?? .null }
            if let on = patch.fillerEnabled { o["filler_enabled"] = .bool(on) }
            if let max = patch.maxQueue { o["max_queue"] = .int(Int64(max)) }
            _ = try await call("PATCH", "api/v2/channels/\(Self.ref(id))", json: .object(o))
        case .retire(let id, let unsent, let to):
            var o: [String: JSONValue] = ["unsent": .string(unsent.rawValue)]
            if let to { o["to"] = .string(to) }
            _ = try await call("POST", "api/v2/channels/\(Self.ref(id))/retire", json: .object(o))
        case .restore(let id):
            _ = try await call("POST", "api/v2/channels/\(Self.ref(id))/restore", json: .object([:]))
        case .config(let patch):
            var o: [String: JSONValue] = [:]
            if let v = patch.organizationId { o["organization_id"] = .string(v) }
            if let v = patch.activeChannelId { o["active_channel_id"] = .string(v) }
            if let v = patch.dailyCronEnabled { o["daily_cron_enabled"] = .bool(v) }
            if let v = patch.cronHourUtc { o["cron_hour_utc"] = .int(Int64(v)) }
            _ = try await call("POST", "api/v2/config", json: .object(o))
        case .clearArchive(let channelId):
            _ = try await call("POST", "api/v2/clear-archive", query: channelId.map { ["channel_id": $0] } ?? [:])
        }
    }

    private func legacyBody(_ d: SocialDraft, media: [SocialMedia]) -> JSONValue {
        .object([
            "text": .string(d.text),
            "channel_id": d.channelId.map(JSONValue.string) ?? .null,
            "tags": .string(d.tags.joined(separator: ",")),
            "media": Self.mediaJSON(media),
            "scheduled_at": Self.date(d.scheduledAt),
            "platform_metadata": Self.metadataJSON(d.platformMetadata),
        ])
    }

    private func pushV1(_ op: SocialOp, media: [SocialMedia]?, resolve: (String) -> String?,
                        current: (String) -> SocialDraft?) async throws -> Int? {
        func id(_ ref: String) throws -> String {
            guard let r = resolve(ref) else { throw APIError.rejected(status: 404, message: "Post not found on the server") }
            return r
        }
        switch op {
        case .create(let input):
            struct Created: Decodable { let id: Int }
            let draft = SocialDraft(text: input.text, channelId: input.channelId, tags: input.tags,
                                    scheduledAt: input.scheduledAt, platformMetadata: input.platformMetadata, createdAt: Date())
            let r = try await json(Created.self, "POST", "api/drafts", body: legacyBody(draft, media: media ?? []))
            return r.id
        case .update(let ref, _):
            guard let d = current(ref) else { return nil }
            _ = try await call("PUT", "api/drafts/\(try id(ref))", json: legacyBody(d, media: media ?? d.media))
        case .delete(let ref):
            guard let r = resolve(ref) else { return nil }
            _ = try await call("DELETE", "api/drafts/\(r)")
        case .retry(let ref, _, _):
            _ = try await call("POST", "api/drafts/\(try id(ref))/retry")
        case .unqueue(let ref):
            guard let d = current(ref), let postId = d.bufferPostId else { return nil }
            _ = try await call("POST", "api/buffer/delete-post", json: .object(["postId": .string(postId)]))
        case .duplicate(let ref, _, _):
            guard let d = current(ref) else { return nil }
            _ = try await call("POST", "api/drafts", json: legacyBody(d, media: d.media))
        case .move(let refs, _):
            for ref in refs {
                guard let d = current(ref), let r = resolve(ref) else { continue }
                _ = try await call("PUT", "api/drafts/\(r)", json: legacyBody(d, media: d.media))
            }
        case .config(let patch):
            var o: [String: JSONValue] = [:]
            if let v = patch.organizationId { o["organization_id"] = .string(v) }
            if let v = patch.activeChannelId { o["active_channel_id"] = .string(v) }
            if let v = patch.dailyCronEnabled { o["daily_cron_enabled"] = .string(v ? "true" : "false") }
            _ = try await call("POST", "api/config", json: .object(o))
        case .clearArchive:
            // The first version's Clear Archive also deletes unsent drafts whose date passed (dossier B-2): never call it.
            throw APIError.rejected(status: 400, message: "Clearing the archive safely needs BufferBuddy 2 on the server (backend/bufferbuddy/DEPLOY.md).")
        case .channel, .retire, .restore:
            throw APIError.rejected(status: 400, message: Self.needsUpdate)
        }
        return nil
    }
}

/// How a staged file is sent: BufferBuddy 2 takes the raw file (streamed); the first version takes multipart.
public struct SocialUploadRequest: Equatable, Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    /// For multipart: the body file is written by `SocialMultipart.write`.
    public var multipartBoundary: String?

    public static func make(baseURL: URL, token: String?, version: Int, mimeType: String, fileSize: Int, boundary: String = "nowfrog-\(UUID().uuidString)") -> SocialUploadRequest {
        var base = baseURL.absoluteString
        if !base.hasSuffix("/") { base += "/" }
        var headers: [String: String] = ["Accept": "application/json"]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        if version >= 2 {
            headers["Content-Type"] = mimeType
            headers["Content-Length"] = String(fileSize)
            return SocialUploadRequest(method: "PUT", url: URL(string: base + "api/v2/media")!, headers: headers, multipartBoundary: nil)
        }
        headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        return SocialUploadRequest(method: "POST", url: URL(string: base + "api/upload")!, headers: headers, multipartBoundary: boundary)
    }

    /// Maps an upload's HTTP answer like `APIClient` does (the login page means the login is gone).
    public static func result(status: Int, contentType: String?, body: Data) throws -> SocialMedia {
        switch status {
        case 200..<300:
            if contentType?.lowercased().contains("text/html") == true { throw APIError.unauthorized }
            return try decode(body)
        case 401, 403: throw APIError.unauthorized
        case 500...: throw APIError.server(status: status)
        default: throw APIError.rejected(status: status, message: APIClient.message(body))
        }
    }

    /// Reads the server's answer to an upload.
    public static func decode(_ body: Data) throws -> SocialMedia {
        do {
            let r = try SocialWire.decoder().decode(SocialWire.Upload.self, from: body)
            return SocialMedia(url: r.url, type: r.type)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }
}

/// Writes a multipart body to a file in chunks, so a 100 MB video never sits in memory.
public enum SocialMultipart {
    public static func write(file: URL, fieldName: String = "file", fileName: String, mimeType: String, boundary: String, to output: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        guard fm.createFile(atPath: output.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: output)
        defer { try? out.close() }
        let safeName = fileName.replacingOccurrences(of: "\"", with: "")
        let head = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(safeName)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
        try out.write(contentsOf: Data(head.utf8))
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
        try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }
}
