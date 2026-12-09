import Foundation

/// Scopus measured on the phone: the owner's Elsevier API key works only from the university network (UniMe), which
/// the Worker on Cloudflare never is. The key lives in the Keychain and goes only to api.elsevier.com; the reading
/// (numbers and papers, never the key) is then posted to the Worker (`POST /presence/readings/scopus`).
public enum ScopusPhoneError: Error, Equatable, Sendable, LocalizedError {
    /// 401/403: the key is refused from this network (not on UniMe or its VPN), or the key is wrong.
    case networkGated
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .networkGated: return "Scopus refused the key from this network (connect to the UniMe network or VPN)"
        case .unexpected(let why): return "Scopus: \(why)"
        }
    }
}

/// What the app posts to the Worker. Only the fields the Worker accepts.
public struct ScopusPhoneReading: Codable, Equatable, Sendable {
    public struct Papers: Codable, Equatable, Sendable {
        public var total: Int
        public var complete: Bool
        public var papers: [PresencePaper]

        public init(total: Int, complete: Bool, papers: [PresencePaper]) {
            self.total = total
            self.complete = complete
            self.papers = papers
        }
    }

    public var handle: String
    public var metrics: [String: Double]
    public var papers: Papers?

    public init(handle: String, metrics: [String: Double], papers: Papers?) {
        self.handle = handle
        self.metrics = metrics
        self.papers = papers
    }
}

public struct ScopusSearchPage: Equatable, Sendable {
    public var total: Int
    public var papers: [PresencePaper]
}

/// Elsevier JSON (Author Retrieval `view=METRICS`, Scopus Search) → Presence values.
public enum ScopusParse {
    /// Authors listed per paper; more become "et al." (as the Worker does).
    static let maxAuthors = 10

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ScopusPhoneError.unexpected("not JSON") }
        return o
    }

    private static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, !(v is Bool) { return n.doubleValue }
        if let s = v as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
        return nil
    }

    private static func text(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// documents, citations, citedBy, hIndex, coauthors (the Worker's metric keys).
    public static func metrics(_ data: Data) throws -> [String: Double] {
        let root = try object(data)["author-retrieval-response"]
        guard let item = (root as? [[String: Any]])?.first ?? (root as? [String: Any]) else { throw ScopusPhoneError.unexpected("author not found") }
        let core = item["coredata"] as? [String: Any] ?? [:]
        var m: [String: Double] = [:]
        m["documents"] = number(core["document-count"])
        m["citations"] = number(core["citation-count"])
        m["citedBy"] = number(core["cited-by-count"])
        m["hIndex"] = number(item["h-index"])
        m["coauthors"] = number(item["coauthor-count"])
        guard !m.isEmpty else { throw ScopusPhoneError.unexpected("no metrics in the answer") }
        return m
    }

    public static func search(_ data: Data) throws -> ScopusSearchPage {
        guard let results = try object(data)["search-results"] as? [String: Any] else { throw ScopusPhoneError.unexpected("no search results") }
        var papers: [PresencePaper] = []
        for e in results["entry"] as? [[String: Any]] ?? [] {
            guard let title = text(e["dc:title"]) else { continue }
            var p = PresencePaper(title: title)
            let names = (e["author"] as? [[String: Any]] ?? []).compactMap { text($0["authname"]) }
            if !names.isEmpty {
                p.authors = names.prefix(maxAuthors).joined(separator: ", ") + (names.count > maxAuthors ? " et al." : "")
            } else {
                p.authors = text(e["dc:creator"])
            }
            p.venue = text(e["prism:publicationName"])
            if let date = text(e["prism:coverDate"]), date.count >= 4 { p.year = Int(date.prefix(4)) }
            p.citations = number(e["citedby-count"]).map { Int($0) }
            p.doi = text(e["prism:doi"])
            let links = e["link"] as? [[String: Any]] ?? []
            p.url = links.first { ($0["@ref"] as? String) == "scopus" }.flatMap { text($0["@href"]) }
            papers.append(p)
        }
        let total = number(results["opensearch:totalResults"]).map { Int($0) } ?? papers.count
        return ScopusSearchPage(total: total, papers: papers)
    }

    /// The Scopus Author ID, also from a pasted profile link (`…?authorId=…`).
    public static func authorId(_ handle: String) -> String {
        let h = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if let items = URLComponents(string: h)?.queryItems, let id = items.first(where: { $0.name == "authorId" })?.value, !id.isEmpty {
            return id
        }
        return h
    }
}

/// Calls api.elsevier.com from the phone with the owner's key.
public struct ScopusPhoneClient: Sendable {
    private let api: APIClient
    /// COMPLETE view (all authors) pages hold 25 entries; STANDARD (first author only) up to 200.
    static let completePage = 25
    static let completeMaxPages = 20
    static let standardPage = 200
    static let standardMaxPages = 5

    public init(apiKey: String, transport: HTTPTransport) {
        api = APIClient(baseURL: URL(string: "https://api.elsevier.com")!, auth: .header(name: "X-ELS-APIKey", value: apiKey),
                        transport: transport)
    }

    /// The author's numbers and papers. Throws `.networkGated` when the key is refused (not on the UniMe network);
    /// a failing papers search keeps the numbers.
    public func read(handle: String) async throws -> ScopusPhoneReading {
        let id = ScopusParse.authorId(handle)
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
        let metrics: [String: Double]
        do {
            let r = try await api.raw("GET", "content/author/author_id/\(encoded)", query: ["view": "METRICS"], body: nil, headers: [:])
            metrics = try ScopusParse.metrics(r.body)
        } catch APIError.unauthorized {
            throw ScopusPhoneError.networkGated
        }
        var papers: ScopusPhoneReading.Papers?
        do {
            papers = try await search(id, view: "COMPLETE", pageSize: Self.completePage, maxPages: Self.completeMaxPages)
        } catch APIError.unauthorized {
            papers = try? await search(id, view: "STANDARD", pageSize: Self.standardPage, maxPages: Self.standardMaxPages)
        } catch {
            papers = nil
        }
        return ScopusPhoneReading(handle: handle, metrics: metrics, papers: papers)
    }

    private func search(_ id: String, view: String, pageSize: Int, maxPages: Int) async throws -> ScopusPhoneReading.Papers {
        var papers: [PresencePaper] = []
        var total = 0
        for page in 0..<maxPages {
            let query = ["query": "AU-ID(\(id))", "sort": "-coverDate", "view": view, "count": String(pageSize), "start": String(page * pageSize)]
            let r = try await api.raw("GET", "content/search/scopus", query: query, body: nil, headers: [:])
            let result = try ScopusParse.search(r.body)
            total = result.total
            papers += result.papers
            if result.papers.isEmpty || papers.count >= total { break }
        }
        return ScopusPhoneReading.Papers(total: max(total, papers.count), complete: papers.count >= total, papers: papers)
    }
}

/// How Scopus is shown when its key only works on the university network.
public enum PresenceScopus {
    /// The Worker's or the phone's "HTTP 401/403": the key refused from that network.
    public static func isAccessRefusal(_ reason: String) -> Bool {
        reason.range(of: #"HTTP 40[13]\b"#, options: .regularExpression) != nil
    }

    /// The quiet line instead of an error.
    public static func quietLine(lastGoodDay: String?) -> String {
        let base = "Scopus: connect to the UniMe network to update"
        guard let lastGoodDay else { return base }
        return "\(base) · last value from \(lastGoodDay)"
    }
}
