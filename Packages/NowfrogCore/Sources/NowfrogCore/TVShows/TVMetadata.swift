import Foundation

/// A search hit, as the web app's search cards show it.
public struct TVSearchResult: Equatable, Sendable, Identifiable {
    public let id: ShowID
    public let name: String
    public let image: String?
    public let year: String
    public let episodes: Int?
    public let source: ShowSource

    public init(id: ShowID, name: String, image: String?, year: String, episodes: Int?, source: ShowSource) {
        self.id = id
        self.name = name
        self.image = image
        self.year = year
        self.episodes = episodes
        self.source = source
    }

    /// `year · N eps`
    public var metaLine: String {
        [year, episodes.map { "\($0) eps" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// The public metadata APIs TVfrog uses (TVMaze, Jikan/MyAnimeList, Kitsu, AniList), called from the phone as the
/// web app calls them from the browser: no keys, no proxy. Shapes match `app.js` fetchAndStoreShow*/getEpisodes.
public struct TVMetadataClient: Sendable {
    let tvmaze: APIClient
    let jikan: APIClient
    let kitsu: APIClient
    let anilist: APIClient
    /// Pause between Jikan pages (its limit is about 3 requests a second).
    let pageDelay: Double
    let searchTimeout: Double
    let timeout: Double

    public init(transport: HTTPTransport, pageDelay: Double = 0.35, searchTimeout: Double = 5, timeout: Double = 12) {
        tvmaze = APIClient(baseURL: URL(string: "https://api.tvmaze.com")!, auth: .none, transport: transport)
        jikan = APIClient(baseURL: URL(string: "https://api.jikan.moe/v4")!, auth: .none, transport: transport)
        kitsu = APIClient(baseURL: URL(string: "https://kitsu.app/api/edge")!, auth: .none, transport: transport)
        anilist = APIClient(baseURL: URL(string: "https://graphql.anilist.co")!, auth: .none, transport: transport)
        self.pageDelay = pageDelay
        self.searchTimeout = searchTimeout
        self.timeout = timeout
    }

    // MARK: Search

    /// All four sources at once; a slow or failing source is skipped. Duplicates (same title letters and digits)
    /// keep the first, in the order TVMaze, Kitsu, Jikan, AniList.
    public func search(_ query: String) async -> [TVSearchResult] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        async let a = guarded { try await searchTVMaze(q) }
        async let b = guarded { try await searchKitsu(q) }
        async let c = guarded { try await searchJikan(q) }
        async let d = guarded { try await searchAniList(q) }
        let groups = await [a, b, c, d]
        var seen = Set<String>()
        var out: [TVSearchResult] = []
        for r in groups.flatMap({ $0 }) where !r.name.isEmpty {
            let key = String(r.name.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) })
            if !key.isEmpty, !seen.insert(key).inserted { continue }
            out.append(r)
        }
        return out
    }

    private func guarded(_ work: @escaping @Sendable () async throws -> [TVSearchResult]) async -> [TVSearchResult] {
        (try? await withTimeout(searchTimeout, work)) ?? []
    }

    func searchTVMaze(_ q: String) async throws -> [TVSearchResult] {
        let v = try await json(tvmaze, "search/shows", query: ["q": q])
        return v.arrayValue.map { $0["show"] ?? $0 }.compactMap { s in
            guard let id = s["id"]?.intValue else { return nil }
            return TVSearchResult(id: .number(id), name: s["name"]?.stringValue ?? "", image: s["image"]?["medium"]?.stringValue,
                                  year: String((s["premiered"]?.stringValue ?? "").prefix(4)), episodes: nil, source: .tvmaze)
        }
    }

    func searchJikan(_ q: String) async throws -> [TVSearchResult] {
        let v = try await json(jikan, "anime", query: ["q": q, "limit": "15", "sfw": "true"])
        return (v["data"]?.arrayValue ?? []).compactMap { a in
            guard let id = a["mal_id"]?.intValue else { return nil }
            return TVSearchResult(id: .string("mal-\(id)"), name: a["title_english"]?.stringValue ?? a["title"]?.stringValue ?? "",
                                  image: a["images"]?["jpg"]?["image_url"]?.stringValue,
                                  year: String((a["aired"]?["from"]?.stringValue ?? "").prefix(4)), episodes: a["episodes"]?.intValue, source: .jikan)
        }
    }

    func searchKitsu(_ q: String) async throws -> [TVSearchResult] {
        let v = try await json(kitsu, "anime", query: ["filter[text]": q, "page[limit]": "15"], headers: Self.kitsuHeaders)
        return (v["data"]?.arrayValue ?? []).compactMap { a in
            guard let id = a["id"]?.stringValue ?? a["id"]?.intValue.map(String.init) else { return nil }
            let at = a["attributes"]
            return TVSearchResult(id: .string("kitsu-\(id)"), name: at?["titles"]?["en"]?.stringValue ?? at?["canonicalTitle"]?.stringValue ?? "",
                                  image: at?["posterImage"]?["small"]?.stringValue ?? at?["posterImage"]?["medium"]?.stringValue,
                                  year: String((at?["startDate"]?.stringValue ?? "").prefix(4)), episodes: at?["episodeCount"]?.intValue, source: .kitsu)
        }
    }

    func searchAniList(_ q: String) async throws -> [TVSearchResult] {
        let query = "query($q:String){Page(page:1,perPage:15){media(search:$q,type:ANIME,sort:SEARCH_MATCH){id title{english romaji}coverImage{medium large}episodes startDate{year}status}}}"
        let v = try await graphQL(query, variables: ["q": .string(q)])
        return (v["data"]?["Page"]?["media"]?.arrayValue ?? []).compactMap { m in
            guard let id = m["id"]?.intValue else { return nil }
            return TVSearchResult(id: .string("al-\(id)"), name: m["title"]?["english"]?.stringValue ?? m["title"]?["romaji"]?.stringValue ?? "",
                                  image: m["coverImage"]?["large"]?.stringValue ?? m["coverImage"]?["medium"]?.stringValue,
                                  year: m["startDate"]?["year"]?.intValue.map(String.init) ?? "", episodes: m["episodes"]?.intValue, source: .anilist)
        }
    }

    // MARK: Shows

    /// Fresh metadata for the file's `showData`; for TVMaze also the episodes (fetched together anyway).
    /// `added_date` is left empty: the file keeps the first one (see `TVOp.upsertShow`).
    public func fetchShow(_ id: ShowID) async throws -> (ShowSnapshot, [Episode]?) {
        try await withTimeout(timeout * 3) {
            switch id.source {
            case .tvmaze: return try await tvmazeShow(id)
            case .jikan: return (try await jikanShow(id), nil)
            case .kitsu: return (try await kitsuShow(id), nil)
            case .anilist: return (try await aniListShow(id), nil)
            }
        }
    }

    /// Episodes by season then number; specials (no number, season 0) left out, as in the web app.
    public func fetchEpisodes(_ id: ShowID, snapshot: ShowSnapshot?) async throws -> [Episode] {
        let list: [Episode] = try await withTimeout(timeout * 4) {
            switch id.source {
            case .tvmaze: return try await tvmazeEpisodes(id.sourceID)
            case .jikan: return try await jikanEpisodes(id.sourceID)
            case .kitsu: return try await kitsuEpisodes(id.sourceID)
            case .anilist: return try await aniListEpisodes(id.sourceID, fallbackCount: snapshot?.episodeCount ?? 0)
            }
        }
        return TVSchedule.sorted(list.filter { $0.season >= 1 })
    }

    func tvmazeShow(_ id: ShowID) async throws -> (ShowSnapshot, [Episode]) {
        let sid = id.sourceID
        async let showJSON = json(tvmaze, "shows/\(sid)")
        async let castJSON = guardedJSON(tvmaze, "shows/\(sid)/cast")
        async let episodes = tvmazeEpisodes(sid)
        let s = try await showJSON
        let castRaw = await castJSON
        let eps = (try? await episodes) ?? []
        guard let num = s["id"]?.intValue else { throw APIError.decoding("TVMaze show without id") }
        var snap = ShowSnapshot(id: .number(num), name: s["name"]?.stringValue ?? "")
        snap.image = Self.image(s["image"]?["medium"]?.stringValue, s["image"]?["original"]?.stringValue)
        snap.genres = s["genres"]?.arrayValue.compactMap(\.stringValue) ?? []
        snap.premiered = s["premiered"]?.stringValue
        snap.ended = s["ended"]?.stringValue
        snap.status = s["status"]?.stringValue
        snap.runtime = s["runtime"]?.intValue
        snap.averageRuntime = s["averageRuntime"]?.intValue
        snap.network = s["network"]?["name"]?.stringValue ?? s["webChannel"]?["name"]?.stringValue
        snap.country = s["network"]?["country"]?["code"]?.stringValue ?? s["webChannel"]?["country"]?["code"]?.stringValue
        snap.rating = s["rating"]?["average"]?.doubleValue
        snap.summary = s["summary"]?.stringValue ?? ""
        snap.url = s["url"]?.stringValue ?? ""
        snap.cast = (castRaw?.arrayValue ?? []).prefix(12).map { c in
            CastMember(personID: c["person"]?["id"], name: c["person"]?["name"]?.stringValue ?? "",
                       character: c["character"]?["name"]?.stringValue ?? "", image: c["person"]?["image"]?["medium"]?.stringValue)
        }
        snap.episodeCount = eps.count
        snap.seasonCount = Set(eps.map(\.season)).count
        return (snap, eps)
    }

    func tvmazeEpisodes(_ sid: String) async throws -> [Episode] {
        let v = try await json(tvmaze, "shows/\(sid)/episodes", query: ["specials": "1"])
        return TVSchedule.sorted(v.arrayValue.compactMap { e in
            guard let season = e["season"]?.intValue, season >= 1, let number = e["number"]?.intValue else { return nil }
            return Episode(season: season, number: number, name: e["name"]?.stringValue ?? "", airdate: e["airdate"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
                           airstamp: e["airstamp"]?.stringValue, runtime: e["runtime"]?.intValue,
                           summary: e["summary"]?.stringValue.map(TVHTMLText.plain).flatMap { $0.isEmpty ? nil : $0 },
                           image: e["image"]?["medium"]?.stringValue)
        })
    }

    func jikanShow(_ id: ShowID) async throws -> ShowSnapshot {
        let mid = id.sourceID
        let full = try await json(jikan, "anime/\(mid)/full")
        guard let a = full["data"] else { throw APIError.decoding("Jikan anime without data") }
        try await pause()
        let chars = await guardedJSON(jikan, "anime/\(mid)/characters")
        var snap = ShowSnapshot(id: .string("mal-\(mid)"), name: a["title_english"]?.stringValue ?? a["title"]?.stringValue ?? "")
        snap.image = Self.image(a["images"]?["jpg"]?["image_url"]?.stringValue, a["images"]?["jpg"]?["large_image_url"]?.stringValue)
        snap.genres = ((a["genres"]?.arrayValue ?? []) + (a["themes"]?.arrayValue ?? [])).compactMap { $0["name"]?.stringValue }
        snap.premiered = a["aired"]?["from"]?.stringValue.map { String($0.prefix(10)) }
        snap.ended = a["aired"]?["to"]?.stringValue.map { String($0.prefix(10)) }
        snap.status = Self.jikanStatus(a["status"]?.stringValue)
        snap.runtime = a["duration"]?.stringValue.flatMap { Int($0.prefix { $0.isNumber }) }
        snap.network = (a["studios"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.joined(separator: ", ")
        snap.country = "JP"
        snap.rating = a["score"]?.doubleValue
        snap.summary = a["synopsis"]?.stringValue.map { "<p>\($0)</p>" } ?? ""
        snap.url = a["url"]?.stringValue ?? ""
        snap.cast = (chars?["data"]?.arrayValue ?? [])
            .filter { ["Main", "Supporting"].contains($0["role"]?.stringValue ?? "") }
            .prefix(12)
            .map { c in
                CastMember(personID: c["character"]?["mal_id"], name: c["character"]?["name"]?.stringValue ?? "",
                           character: c["role"]?.stringValue ?? "", image: c["character"]?["images"]?["jpg"]?["image_url"]?.stringValue)
            }
        snap.episodeCount = a["episodes"]?.intValue ?? 0
        snap.seasonCount = 1
        snap.source = "jikan"
        return snap
    }

    static func jikanStatus(_ s: String?) -> String? {
        switch s {
        case "Finished Airing": return "Ended"
        case "Currently Airing": return "Running"
        case "Not yet aired": return "Not Yet Aired"
        default: return s
        }
    }

    func jikanEpisodes(_ mid: String) async throws -> [Episode] {
        var out: [Episode] = []
        var page = 1
        while page <= 60 {
            let v = try await json(jikan, "anime/\(mid)/episodes", query: ["page": String(page)])
            let data = v["data"]?.arrayValue ?? []
            if data.isEmpty { break }
            for e in data {
                guard let n = e["mal_id"]?.intValue else { continue }
                let title = e["title"]?.stringValue ?? ""
                let aired = e["aired"]?.stringValue
                out.append(Episode(season: 1, number: n, name: title == "Episode \(n)" ? "" : title,
                                   airdate: aired.map { String($0.prefix(10)) }, airstamp: aired))
            }
            guard v["pagination"]?["has_next_page"]?.boolValue == true else { break }
            page += 1
            try await pause()
        }
        return out
    }

    static let kitsuHeaders = ["Accept": "application/vnd.api+json"]

    func kitsuShow(_ id: ShowID) async throws -> ShowSnapshot {
        let kid = id.sourceID
        let v = try await json(kitsu, "anime/\(kid)", query: ["include": "characters.character"], headers: Self.kitsuHeaders)
        guard let a = v["data"]?["attributes"] else { throw APIError.decoding("Kitsu anime without data") }
        var snap = ShowSnapshot(id: .string("kitsu-\(kid)"),
                                name: a["titles"]?["en"]?.stringValue ?? a["canonicalTitle"]?.stringValue ?? a["titles"]?["en_jp"]?.stringValue ?? "")
        snap.image = Self.image(a["posterImage"]?["small"]?.stringValue ?? a["posterImage"]?["medium"]?.stringValue, a["posterImage"]?["large"]?.stringValue)
        snap.premiered = a["startDate"]?.stringValue
        snap.ended = a["endDate"]?.stringValue
        switch a["status"]?.stringValue {
        case "finished"?: snap.status = "Ended"
        case "current"?: snap.status = "Running"
        case let other: snap.status = other ?? ""
        }
        snap.runtime = a["episodeLength"]?.intValue
        snap.network = ""
        snap.country = "JP"
        snap.rating = a["averageRating"]?.doubleValue.map { $0 / 10 }
        snap.summary = a["synopsis"]?.stringValue.map { "<p>\($0)</p>" } ?? ""
        snap.url = "https://kitsu.app/anime/\(a["slug"]?.stringValue ?? kid)"
        snap.cast = (v["included"]?.arrayValue ?? []).filter { $0["type"]?.stringValue == "characters" }.prefix(12).map { c in
            CastMember(personID: c["id"], name: c["attributes"]?["canonicalName"]?.stringValue ?? c["attributes"]?["name"]?.stringValue ?? "",
                       character: "", image: c["attributes"]?["image"]?["original"]?.stringValue)
        }
        snap.episodeCount = a["episodeCount"]?.intValue ?? 0
        snap.seasonCount = 1
        snap.source = "kitsu"
        return snap
    }

    func kitsuEpisodes(_ kid: String) async throws -> [Episode] {
        var out: [Episode] = []
        var offset = 0
        while offset < 3000 {
            let v = try await json(kitsu, "anime/\(kid)/episodes", query: ["page[limit]": "20", "page[offset]": String(offset)],
                                   headers: Self.kitsuHeaders)
            let data = v["data"]?.arrayValue ?? []
            if data.isEmpty { break }
            for e in data {
                let at = e["attributes"]
                out.append(Episode(season: at?["seasonNumber"]?.intValue ?? 1, number: at?["number"]?.intValue ?? 0,
                                   name: at?["canonicalTitle"]?.stringValue ?? "", airdate: at?["airdate"]?.stringValue, airstamp: nil))
            }
            guard v["links"]?["next"]?.stringValue != nil else { break }
            offset += 20
        }
        return out.filter { $0.number > 0 }
    }

    func aniListShow(_ id: ShowID) async throws -> ShowSnapshot {
        let aid = id.sourceID
        let query = "query($id:Int){Media(id:$id,type:ANIME){id title{english romaji}coverImage{medium large}episodes status startDate{year month day}endDate{year month day}averageScore studios(isMain:true){nodes{name}}genres description(asHtml:true)siteUrl characters(sort:ROLE,page:1,perPage:12){edges{role node{id name{full}image{medium}}}}}}"
        let v = try await graphQL(query, variables: ["id": .int(Int64(aid) ?? 0)])
        guard let a = v["data"]?["Media"], a != .null else { throw APIError.decoding("AniList media not found") }
        var snap = ShowSnapshot(id: .string("al-\(aid)"), name: a["title"]?["english"]?.stringValue ?? a["title"]?["romaji"]?.stringValue ?? "")
        snap.image = Self.image(a["coverImage"]?["large"]?.stringValue ?? a["coverImage"]?["medium"]?.stringValue, a["coverImage"]?["large"]?.stringValue)
        snap.genres = a["genres"]?.arrayValue.compactMap(\.stringValue) ?? []
        snap.premiered = Self.aniListDate(a["startDate"])
        snap.ended = Self.aniListDate(a["endDate"])
        let statusMap = ["FINISHED": "Ended", "RELEASING": "Running", "NOT_YET_RELEASED": "Not Yet Aired",
                         "CANCELLED": "Cancelled", "HIATUS": "Hiatus"]
        let raw = a["status"]?.stringValue ?? ""
        snap.status = statusMap[raw] ?? raw
        snap.network = (a["studios"]?["nodes"]?.arrayValue ?? []).compactMap { $0["name"]?.stringValue }.joined(separator: ", ")
        snap.country = "JP"
        snap.rating = a["averageScore"]?.doubleValue.map { $0 / 10 }
        snap.summary = a["description"]?.stringValue ?? ""
        snap.url = a["siteUrl"]?.stringValue ?? ""
        snap.cast = (a["characters"]?["edges"]?.arrayValue ?? []).prefix(12).map { e in
            CastMember(personID: e["node"]?["id"], name: e["node"]?["name"]?["full"]?.stringValue ?? "",
                       character: e["role"]?.stringValue ?? "", image: e["node"]?["image"]?["medium"]?.stringValue)
        }
        snap.episodeCount = a["episodes"]?.intValue ?? 0
        snap.seasonCount = 1
        snap.source = "anilist"
        return snap
    }

    static func aniListDate(_ d: JSONValue?) -> String? {
        guard let y = d?["year"]?.intValue else { return nil }
        return String(format: "%04d-%02d-%02d", y, d?["month"]?.intValue ?? 1, d?["day"]?.intValue ?? 1)
    }

    /// AniList has no episode list: episodes 1…N are made up, as in the web app, but dated from the airing schedule
    /// when AniList knows it, so anime show up in the calendar and future episodes no longer count as aired.
    func aniListEpisodes(_ aid: String, fallbackCount: Int) async throws -> [Episode] {
        let query = "query($id:Int,$page:Int){Media(id:$id,type:ANIME){episodes nextAiringEpisode{episode airingAt}airingSchedule(page:$page,perPage:50){pageInfo{hasNextPage}nodes{episode airingAt}}}}"
        var stamps: [Int: String] = [:]
        var total = 0
        var page = 1
        while page <= 30 {
            let v = try await graphQL(query, variables: ["id": .int(Int64(aid) ?? 0), "page": .int(Int64(page))])
            guard let m = v["data"]?["Media"], m != .null else { break }
            total = max(total, m["episodes"]?.intValue ?? 0, (m["nextAiringEpisode"]?["episode"]?.intValue ?? 1) - 1)
            let schedule = m["airingSchedule"]
            for n in schedule?["nodes"]?.arrayValue ?? [] {
                guard let ep = n["episode"]?.intValue, let at = n["airingAt"]?.doubleValue else { continue }
                stamps[ep] = TVDates.timestamp(Date(timeIntervalSince1970: at))
                total = max(total, ep)
            }
            guard schedule?["pageInfo"]?["hasNextPage"]?.boolValue == true else { break }
            page += 1
        }
        if total == 0 { total = fallbackCount }
        guard total > 0 else { return [] }
        return (1...total).map { Episode(season: 1, number: $0, airdate: nil, airstamp: stamps[$0]) }
    }

    // MARK: Plumbing

    static func image(_ medium: String?, _ original: String?) -> ShowImage? {
        medium == nil && original == nil ? nil : ShowImage(medium: medium ?? original, original: original ?? medium)
    }

    private func pause() async throws {
        if pageDelay > 0 { try await Task.sleep(nanoseconds: UInt64(pageDelay * 1_000_000_000)) }
    }

    func json(_ api: APIClient, _ path: String, query: [String: String] = [:], headers: [String: String] = [:]) async throws -> JSONValue {
        let r = try await api.raw("GET", path, query: query, body: nil, headers: headers)
        do { return try JSONDecoder().decode(JSONValue.self, from: r.body) } catch { throw APIError.decoding("\(error)") }
    }

    private func guardedJSON(_ api: APIClient, _ path: String) async -> JSONValue? {
        try? await json(api, path)
    }

    func graphQL(_ query: String, variables: [String: JSONValue]) async throws -> JSONValue {
        let body = try JSONEncoder().encode(JSONValue.object(["query": .string(query), "variables": .object(variables)]))
        let r = try await anilist.raw("POST", "", body: body, headers: ["Content-Type": "application/json"])
        do { return try JSONDecoder().decode(JSONValue.self, from: r.body) } catch { throw APIError.decoding("\(error)") }
    }
}

/// Runs `work`, giving up after `seconds` with `APIError.offline` (a dead API must not stall Next Up).
func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw APIError.offline
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw APIError.offline }
        return first
    }
}

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var arrayValue: [JSONValue] {
        if case .array(let a) = self { return a }
        return []
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d) where d.isFinite && d == d.rounded(): return Int(d)
        case .string(let s): return Int(s)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .string(let s): return Double(s)
        default: return number
        }
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }
}
