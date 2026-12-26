import Foundation

/// A Google Takeout zip on Drive (only files named `takeout-…` of type zip that Andrea owns are ever listed).
public struct TakeoutZip: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int64
    /// RFC 3339, from Drive.
    public var createdTime: String?
    /// Drive's `ownedByMe`: a zip someone else shared is never imported (it would be their history, or a forgery).
    public var ownedByMe: Bool

    public init(id: String, name: String, size: Int64, createdTime: String? = nil, ownedByMe: Bool) {
        self.id = id
        self.name = name
        self.size = size
        self.createdTime = createdTime
        self.ownedByMe = ownedByMe
    }

    /// The `YYYYMMDDTHHMMSSZ` stamp after `takeout-` in the name, if the name has one (valid or not).
    var nameStamp: String? {
        let lower = name.lowercased()
        guard let r = lower.range(of: "takeout-") else { return nil }
        let stamp = lower[r.upperBound...].prefix(16)
        guard stamp.count == 16, stamp.last == "z", stamp.dropLast().enumerated().allSatisfy({ i, c in i == 8 ? c == "t" : c.isNumber }) else { return nil }
        return String(stamp).uppercased()
    }

    /// A stamp as a date, only when it is a real one (`20261201T101530Z`; `99999999T999999Z` is nil).
    static func date(stamp: String) -> Date? {
        let c = Array(stamp)
        guard c.count == 16 else { return nil }
        let iso = String(c[0..<4]) + "-" + String(c[4..<6]) + "-" + String(c[6..<8]) + "T" + String(c[9..<11]) + ":"
            + String(c[11..<13]) + ":" + String(c[13..<15]) + "Z"
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        // strict: the date must print back as the same text (no rolled-over 31 February)
        guard let d = f.date(from: iso), f.string(from: d) == iso else { return nil }
        return d
    }

    /// The export this part belongs to: the stamp in `takeout-20261201T101530Z-001.zip` when it is a real date, else
    /// the Drive creation time. `exportDate` reads the same value, so the date check and the choice of export agree.
    public var exportKey: String {
        if let stamp = nameStamp, Self.date(stamp: stamp) != nil { return stamp }
        return createdTime ?? id
    }

    /// When the export was made. Fails closed: a name with a stamp that is not a real date gives nil (the zip is
    /// skipped), never a fallback to another value; without a stamp, Drive's creation time.
    public var exportDate: Date? {
        if let stamp = nameStamp { return Self.date(stamp: stamp) }
        guard let created = createdTime else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: created) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: created)
    }
}

/// What reads the Takeout zips: the Photos Google Drive connection (`GoogleDriveClient`, `drive.readonly`).
public protocol TakeoutDrive: Sendable {
    /// The Takeout zips, newest first.
    func takeoutZips() async throws -> [TakeoutZip]
    /// Bytes `[offset, offset + length)` of a file.
    func range(fileID: String, offset: Int64, length: Int) async throws -> Data
}

extension GoogleDriveClient: TakeoutDrive {
    /// The Drive query: Takeout zips Andrea owns, nothing else.
    public static let takeoutQuery = "name contains 'takeout-' and mimeType = 'application/zip' and 'me' in owners and trashed = false"

    /// `takeoutQuery`, newest first; a file Drive does not mark `ownedByMe` is dropped even if the query let it through.
    public func takeoutZips() async throws -> [TakeoutZip] {
        struct Page: Decodable {
            struct File: Decodable {
                let id: String; let name: String?; let size: String?; let createdTime: String?; let ownedByMe: Bool?
            }
            let files: [File]?
        }
        var c = URLComponents(string: Self.api)!
        c.queryItems = [
            URLQueryItem(name: "q", value: Self.takeoutQuery),
            URLQueryItem(name: "orderBy", value: "createdTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,size,createdTime,ownedByMe)"),
            URLQueryItem(name: "spaces", value: "drive"), URLQueryItem(name: "pageSize", value: "100"),
        ]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let url = c.url!
        let r = try await authorized { HTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \($0)", "Accept": "application/json"]) }
        guard r.status == 200 else { throw GoogleDriveError.http(r.status) }
        let files = (try JSONDecoder().decode(Page.self, from: r.body).files) ?? []
        return files.compactMap { f in
            guard f.ownedByMe == true, let name = f.name, let size = f.size.flatMap(Int64.init), size > 0 else { return nil }
            return TakeoutZip(id: f.id, name: name, size: size, createdTime: f.createdTime, ownedByMe: true)
        }
    }

    /// `files/{id}?alt=media` with a `Range` header (206; a 200 only when the range was the whole file).
    public func range(fileID: String, offset: Int64, length: Int) async throws -> Data {
        let url = Self.mediaURL(fileID)
        let range = "bytes=\(offset)-\(offset + Int64(length) - 1)"
        let r = try await authorized {
            HTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \($0)", "Range": range], maxBytes: length + 1)
        }
        if r.status == 206 || (r.status == 200 && offset == 0 && r.body.count == length) { return r.body }
        throw r.status == 404 ? GoogleDriveError.notFound("Takeout zip") : GoogleDriveError.http(r.status)
    }
}

/// The app's import state (Application Support, internal): which zips were read, how far the views were sent, and
/// the last import for Today's card. Never a title, a video id or a file name.
public struct YouTubeTakeoutState: Codable, Equatable, Sendable {
    /// Drive ids of the zips read (with or without a watch history).
    public var processed: [String] = []
    /// The export whose watch history was imported: older and equal exports are never read again.
    public var lastExport: String?
    /// The newest watched-at second sent to the Worker (every export holds the whole history: only later views go).
    public var sentThrough: Int?
    /// The last search that finished (the daily check).
    public var lastCheckAt: Date?
    /// The last try, finished or not (a failing run waits an hour before the next).
    public var lastAttemptAt: Date?
    /// When an export's watch history was last imported, and what it brought.
    public var lastImportAt: Date?
    public var lastNewViews: Int = 0
    public var lastPending: Int = 0
    public var lastError: String?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case processed, lastExport, sentThrough, lastCheckAt, lastAttemptAt, lastImportAt, lastNewViews, lastPending, lastError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        processed = (try? c.decodeIfPresent([String].self, forKey: .processed)) ?? []
        lastExport = try? c.decodeIfPresent(String.self, forKey: .lastExport)
        sentThrough = try? c.decodeIfPresent(Int.self, forKey: .sentThrough)
        lastCheckAt = try? c.decodeIfPresent(Date.self, forKey: .lastCheckAt)
        lastAttemptAt = try? c.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        lastImportAt = try? c.decodeIfPresent(Date.self, forKey: .lastImportAt)
        lastNewViews = (try? c.decodeIfPresent(Int.self, forKey: .lastNewViews)) ?? 0
        lastPending = (try? c.decodeIfPresent(Int.self, forKey: .lastPending)) ?? 0
        lastError = try? c.decodeIfPresent(String.self, forKey: .lastError)
    }

    /// At most once a day, and an hour after a failed try.
    public func isDue(now: Date) -> Bool {
        if let a = lastAttemptAt, now.timeIntervalSince(a) < 3600 { return false }
        if let c = lastCheckAt, now.timeIntervalSince(c) < 86_400 { return false }
        return true
    }
}

/// Imports the newest Google Takeout export's YouTube watch history from Drive into the Worker: finds the zips,
/// reads only the watch-history member by byte ranges (`ZipRangeReader`), parses it with the PC script's rules
/// (`YouTubeTakeout`), POSTs only the views after the last one sent to `/youtube/history` (the app token; the Worker
/// dedupes anyway), then asks `/youtube/fill` for the durations until none is left. Idempotent and resumable: the
/// state is saved after every zip and every chunk.
public struct YouTubeTakeoutImporter: Sendable {
    public struct Progress: Equatable, Sendable {
        public enum Phase: Equatable, Sendable { case reading, sending, durations }
        public var phase: Phase
        /// Zips read so far, and in this export.
        public var done: Int
        public var total: Int

        public init(phase: Phase, done: Int, total: Int) {
            self.phase = phase
            self.done = done
            self.total = total
        }
    }

    public static let chunk = 4000
    public static let maxFillRounds = 80
    /// The most a watch history may weigh, compressed or inflated (years of views are tens of MB): the inflate
    /// stops past it, and so does every range read.
    public static let maxMember: Int64 = 200 * 1024 * 1024

    let drive: any TakeoutDrive
    let api: APIClient
    let inflate: StoredZip.Inflate

    public init(drive: any TakeoutDrive, api: APIClient, inflate: @escaping StoredZip.Inflate) {
        self.drive = drive
        self.api = api
        self.inflate = inflate
    }

    private struct HistoryBody: Encodable {
        struct Row: Encodable {
            let r: YouTubeTakeout.Row
            func encode(to encoder: Encoder) throws {
                var c = encoder.unkeyedContainer()
                try c.encode(r.id)
                try c.encode(r.t)
                try c.encode(r.shorts)
            }
        }
        let entries: [Row]
    }

    private struct HistoryAnswer: Decodable { let added: Int?; let views: Int?; let pending: Int? }
    private struct FillAnswer: Decodable { let looked: Int?; let pending: Int?; let error: String? }
    private struct Empty: Encodable {}

    /// The zips that may be read: Andrea's own, named `takeout-….zip`, not dated in the future (a day of slack for
    /// clocks and time zones).
    public static func eligible(_ zips: [TakeoutZip], now: Date) -> [TakeoutZip] {
        zips.filter { z in
            guard z.ownedByMe, z.size > 0, z.name.lowercased().hasPrefix("takeout-"), z.name.lowercased().hasSuffix(".zip") else { return false }
            guard let d = z.exportDate else { return false }
            return d <= now.addingTimeInterval(86_400)
        }
    }

    /// The zips to read now: the newest eligible export after `lastExport`, minus the parts already read.
    public static func plan(_ all: [TakeoutZip], state: YouTubeTakeoutState, now: Date) -> (export: String, todo: [TakeoutZip], all: Int)? {
        let zips = eligible(all, now: now)
        let groups = Dictionary(grouping: zips, by: \.exportKey)
        guard let newest = groups.keys.max(), newest > (state.lastExport ?? "") else { return nil }
        let parts = groups[newest]!.sorted { $0.name < $1.name }
        let done = Set(state.processed)
        let todo = parts.filter { !done.contains($0.id) }
        return todo.isEmpty ? nil : (newest, todo, parts.count)
    }

    /// One run. `save` gets the state after each step; `progress` while zips are read and views sent.
    public func run(_ start: YouTubeTakeoutState, now: Date = Date(),
                    progress: @Sendable (Progress) async -> Void = { _ in },
                    save: @Sendable (YouTubeTakeoutState) async -> Void = { _ in }) async throws -> YouTubeTakeoutState {
        var state = start
        state.lastAttemptAt = now
        await save(state)
        do {
            let zips = try await drive.takeoutZips()
            guard let plan = Self.plan(zips, state: state, now: now) else {
                state.lastCheckAt = now
                state.lastError = nil
                await save(state)
                return state
            }
            var done = plan.all - plan.todo.count
            var imported = false
            var added = 0
            for zip in plan.todo {
                await progress(Progress(phase: .reading, done: done, total: plan.all))
                let reader = ZipRangeReader(size: zip.size, maxRead: Self.maxMember) { [drive] offset, length in
                    try await drive.range(fileID: zip.id, offset: offset, length: length)
                }
                let entries = try await reader.entries()
                if let name = YouTubeTakeout.historyMembers(entries.map(\.name)).first, let entry = entries.first(where: { $0.name == name }) {
                    let data = try await reader.data(of: entry, inflate: inflate)
                    let rows = YouTubeTakeout.dedupe(YouTubeTakeout.parse(member: name, data: data).rows)
                    let fresh = rows.filter { $0.t >= (state.sentThrough ?? Int.min) }
                    await progress(Progress(phase: .sending, done: done, total: plan.all))
                    var i = 0
                    while i < fresh.count {
                        let part = Array(fresh[i..<min(i + Self.chunk, fresh.count)])
                        let a: HistoryAnswer = try await api.send("POST", "youtube/history", body: HistoryBody(entries: part.map { .init(r: $0) }))
                        added += a.added ?? 0
                        state.lastPending = a.pending ?? state.lastPending
                        state.sentThrough = max(state.sentThrough ?? Int.min, part.last!.t)
                        await save(state)
                        i += Self.chunk
                    }
                    imported = true
                }
                state.processed.append(zip.id)
                done += 1
                await save(state)
                if imported { break }
            }
            if imported {
                state.lastExport = plan.export
                state.lastImportAt = now
                state.lastNewViews = added
                await save(state)
                await progress(Progress(phase: .durations, done: plan.all, total: plan.all))
                for _ in 0..<Self.maxFillRounds {
                    let f: FillAnswer = try await api.send("POST", "youtube/fill", body: Empty())
                    state.lastPending = f.pending ?? 0
                    if f.error != nil || (f.pending ?? 0) == 0 || (f.looked ?? 0) == 0 { break }
                }
            }
            // keep the processed list to this export's parts (older ones are skipped by `lastExport`)
            let current = Set(zips.filter { $0.exportKey == plan.export }.map(\.id))
            state.processed = state.processed.filter(current.contains)
            state.lastCheckAt = now
            state.lastError = nil
            await save(state)
            return state
        } catch {
            state.lastError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            await save(state)
            throw error
        }
    }
}

/// `Library/Application Support/nowfrog/youtube-takeout-import.json`.
public struct YouTubeTakeoutStateStore: Sendable {
    public static let name = "youtube-takeout-import"
    let store: JSONFileStore

    public init(directory: URL) {
        store = JSONFileStore(directory: directory)
    }

    public func load() -> YouTubeTakeoutState {
        ((try? store.read(YouTubeTakeoutState.self, name: Self.name)) ?? nil) ?? YouTubeTakeoutState()
    }

    public func save(_ s: YouTubeTakeoutState) {
        try? store.write(s, name: Self.name)
    }
}
