import Foundation

// MARK: Listings and the match learnt from them

public enum PossessionEbayCondition: String, Codable, CaseIterable, Sendable, Identifiable {
    case any, new, used

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .any: return "Any"
        case .new: return "New"
        case .used: return "Used"
        }
    }
}

/// One current eBay listing as the Worker returns it (asking price, not a sale). Shown in the picker only: the
/// thumbnail is loaded from eBay's URL and never stored.
public struct PossessionEbayListing: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var price: Decimal
    public var currency: String
    public var condition: String?
    public var epid: String?
    public var categoryId: String?
    public var image: String?
    public var url: String?

    public init(id: String, title: String, price: Decimal, currency: String = "EUR", condition: String? = nil,
                epid: String? = nil, categoryId: String? = nil, image: String? = nil, url: String? = nil) {
        self.id = id
        self.title = title
        self.price = price
        self.currency = currency
        self.condition = condition
        self.epid = epid
        self.categoryId = categoryId
        self.image = image
        self.url = url
    }
}

/// How to find exactly this product on eBay, learnt from the listings Andrea ticked. The weekly refresh searches
/// with this, never with the raw name. Only these fields ever leave the phone (no names, places, photos or prices
/// other than the sanity range).
public struct PossessionEbayMatch: Codable, Equatable, Hashable, Sendable {
    public var query: String
    /// eBay product id shared by most ticked listings: the most precise match ("Match by eBay Product").
    public var epid: String?
    /// The barcode, when the search was made by scanning it.
    public var gtin: String?
    /// The dominant category of the ticked listings.
    public var categoryId: String?
    /// Words that mark the wrong listings (accessories, parts, other models): titles containing one are dropped.
    public var exclude: [String]
    public var condition: PossessionEbayCondition
    /// Prices outside this range are junk (0.3×–3× the accepted median by default).
    public var minPrice: Decimal?
    public var maxPrice: Decimal?
    public var marketplace: String

    public init(query: String, epid: String? = nil, gtin: String? = nil, categoryId: String? = nil, exclude: [String] = [],
                condition: PossessionEbayCondition = .any, minPrice: Decimal? = nil, maxPrice: Decimal? = nil,
                marketplace: String = "EBAY_IT") {
        self.query = query
        self.epid = epid
        self.gtin = gtin
        self.categoryId = categoryId
        self.exclude = exclude
        self.condition = condition
        self.minPrice = minPrice
        self.maxPrice = maxPrice
        self.marketplace = marketplace
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        epid = try c.decodeIfPresent(String.self, forKey: .epid)
        gtin = try c.decodeIfPresent(String.self, forKey: .gtin)
        categoryId = try c.decodeIfPresent(String.self, forKey: .categoryId)
        exclude = try c.decodeIfPresent([String].self, forKey: .exclude) ?? []
        condition = (try? c.decodeIfPresent(PossessionEbayCondition.self, forKey: .condition)) ?? .any
        minPrice = try c.decodeIfPresent(Decimal.self, forKey: .minPrice)
        maxPrice = try c.decodeIfPresent(Decimal.self, forKey: .maxPrice)
        marketplace = try c.decodeIfPresent(String.self, forKey: .marketplace) ?? "EBAY_IT"
    }
}

/// One weekly reading kept for the item's sparkline.
public struct PossessionValuePoint: Codable, Equatable, Hashable, Sendable {
    public var at: Date
    public var value: Decimal

    public init(at: Date, value: Decimal) {
        self.at = at
        self.value = value
    }
}

/// An item re-priced from eBay every week by the Worker.
public struct PossessionEbayTracking: Codable, Equatable, Hashable, Sendable {
    public static let maxHistory = 156

    public var match: PossessionEbayMatch
    /// "Notify on Big Rises" for this item.
    public var notifyRises: Bool
    /// The median when Andrea accepted it; then the median of the last rise notification.
    public var riseReference: Decimal
    public var history: [PossessionValuePoint]
    /// When the Worker last looked (even when it found too few listings).
    public var checkedAt: Date?
    /// The last check found fewer than 3 matching listings: the value stayed as it was.
    public var notEnoughListings: Bool

    public init(match: PossessionEbayMatch, notifyRises: Bool = true, riseReference: Decimal, history: [PossessionValuePoint] = [],
                checkedAt: Date? = nil, notEnoughListings: Bool = false) {
        self.match = match
        self.notifyRises = notifyRises
        self.riseReference = riseReference
        self.history = history
        self.checkedAt = checkedAt
        self.notEnoughListings = notEnoughListings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        match = try c.decode(PossessionEbayMatch.self, forKey: .match)
        notifyRises = try c.decodeIfPresent(Bool.self, forKey: .notifyRises) ?? true
        riseReference = try c.decodeIfPresent(Decimal.self, forKey: .riseReference) ?? 0
        history = (try? c.decodeIfPresent([PossessionValuePoint].self, forKey: .history)) ?? []
        checkedAt = try c.decodeIfPresent(Date.self, forKey: .checkedAt)
        notEnoughListings = try c.decodeIfPresent(Bool.self, forKey: .notEnoughListings) ?? false
    }
}

/// The statistics of a set of asking prices.
public struct PossessionPriceStats: Equatable, Sendable {
    public var median: Decimal
    public var p25: Decimal
    public var p75: Decimal
    public var count: Int
}

/// Picking the right listings and learning how to find them again.
public enum PossessionEbayMatcher {
    /// Title words that mean "not the product itself" (Italian and English).
    public static let junkWords: [String] = [
        "per", "for", "cover", "custodia", "case", "ricambi", "ricambio", "parts", "part", "broken", "rotto", "rotta",
        "guasto", "guasta", "non funzionante", "not working", "box only", "scatola", "solo", "only", "replacement",
        "compatibile", "compatible", "adattatore", "adapter", "skin", "pellicola", "leggi",
    ]

    /// Minimum listings for a weekly value to replace the previous one.
    public static let minimumListings = 3

    /// Quantile with linear interpolation between closest ranks (the same rule as the Worker).
    public static func quantile(_ sorted: [Decimal], _ q: Double) -> Decimal {
        guard !sorted.isEmpty else { return 0 }
        let pos = Double(sorted.count - 1) * q
        let lo = Int(pos.rounded(.down)), hi = Int(pos.rounded(.up))
        let frac = Decimal(pos - Double(lo))
        return sorted[lo] + (sorted[hi] - sorted[lo]) * frac
    }

    public static func stats(_ prices: [Decimal]) -> PossessionPriceStats? {
        guard !prices.isEmpty else { return nil }
        let s = prices.sorted()
        return PossessionPriceStats(median: FinanceMath.round(quantile(s, 0.5)), p25: FinanceMath.round(quantile(s, 0.25)),
                                    p75: FinanceMath.round(quantile(s, 0.75)), count: s.count)
    }

    /// Prices outside Q1 − 1.5·IQR … Q3 + 1.5·IQR (needs at least 4 prices to judge).
    public static func outliers(_ listings: [PossessionEbayListing]) -> Set<String> {
        guard listings.count >= 4 else { return [] }
        let s = listings.map(\.price).sorted()
        let q1 = quantile(s, 0.25), q3 = quantile(s, 0.75)
        let iqr = q3 - q1
        let lo = q1 - iqr * Decimal(1.5), hi = q3 + iqr * Decimal(1.5)
        return Set(listings.filter { $0.price < lo || $0.price > hi }.map(\.id))
    }

    /// The junk word a title contains, if any (whole words; "non funzionante" as a phrase). Words that are part of
    /// the query itself never count ("Custodia Peli" searched for on purpose).
    public static func junk(in title: String, query: String = "") -> String? {
        let words = Set(tokens(title))
        let folded = " " + tokens(title).joined(separator: " ") + " "
        let asked = Set(tokens(query))
        for j in junkWords where !asked.contains(j) {
            if j.contains(" ") {
                if folded.contains(" \(j) ") { return j }
            } else if words.contains(j) {
                return j
            }
        }
        return nil
    }

    /// What starts ticked: everything but IQR outliers and titles with a junk word.
    public static func defaultSelection(_ listings: [PossessionEbayListing], query: String) -> Set<String> {
        let out = outliers(listings)
        return Set(listings.filter { !out.contains($0.id) && junk(in: $0.title, query: query) == nil }.map(\.id))
    }

    /// The listing's currency must match the most common one (eBay.it can show foreign listings in other currencies).
    public static func estimate(_ listings: [PossessionEbayListing], selected: Set<String>, match: PossessionEbayMatch,
                                at: Date) -> PossessionEbayEstimate? {
        let ticked = listings.filter { selected.contains($0.id) }
        guard let currency = dominant(ticked.map(\.currency)) else { return nil }
        guard let s = stats(ticked.filter { $0.currency == currency }.map(\.price)) else { return nil }
        return PossessionEbayEstimate(median: s.median, p25: s.p25, p75: s.p75, count: s.count, currency: currency,
                                      query: match.query, marketplace: match.marketplace, at: at)
    }

    /// The match learnt from the ticked listings: epid when most of them share one, the dominant category, the
    /// words common in the unticked titles but in none of the ticked ones, and a 0.3×–3× sanity range.
    public static func learn(_ listings: [PossessionEbayListing], selected: Set<String>, query: String,
                             condition: PossessionEbayCondition, gtin: String? = nil, marketplace: String = "EBAY_IT") -> PossessionEbayMatch {
        let ticked = listings.filter { selected.contains($0.id) }
        let unticked = listings.filter { !selected.contains($0.id) }
        var epid: String?
        if let e = dominant(ticked.compactMap(\.epid)), ticked.filter({ $0.epid == e }).count * 2 > ticked.count, ticked.count >= 2 {
            epid = e
        }
        let category = dominant(ticked.compactMap(\.categoryId))
        let median = stats(ticked.map(\.price))?.median
        return PossessionEbayMatch(query: query, epid: epid, gtin: gtin, categoryId: category,
                                   exclude: excludes(ticked: ticked, unticked: unticked, query: query),
                                   condition: condition, minPrice: median.map { FinanceMath.round($0 * Decimal(0.3)) },
                                   maxPrice: median.map { FinanceMath.round($0 * 3) }, marketplace: marketplace)
    }

    /// Words (3+ letters) in at least two unticked titles (or the only one) and in no ticked title, most common
    /// first, at most 8; words of the query never.
    public static func excludes(ticked: [PossessionEbayListing], unticked: [PossessionEbayListing], query: String) -> [String] {
        guard !unticked.isEmpty else { return [] }
        let kept = Set(ticked.flatMap { tokens($0.title) })
        let asked = Set(tokens(query))
        var counts: [String: Int] = [:]
        for l in unticked {
            for w in Set(tokens(l.title)) where w.count >= 3 && !kept.contains(w) && !asked.contains(w) && !w.allSatisfy(\.isNumber) {
                counts[w, default: 0] += 1
            }
        }
        let needed = unticked.count == 1 ? 1 : 2
        return counts.filter { $0.value >= needed }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(8).map(\.key)
    }

    /// Whether a listing passes a saved match (the Worker applies the same filter).
    public static func passes(_ l: PossessionEbayListing, _ m: PossessionEbayMatch) -> Bool {
        let words = Set(tokens(l.title))
        for e in m.exclude {
            let t = tokens(e)
            if t.count == 1, words.contains(t[0]) { return false }
            if t.count > 1, (" " + tokens(l.title).joined(separator: " ") + " ").contains(" " + t.joined(separator: " ") + " ") { return false }
        }
        if let c = m.categoryId, m.epid == nil, let lc = l.categoryId, lc != c { return false }
        if let min = m.minPrice, l.price < min { return false }
        if let max = m.maxPrice, l.price > max { return false }
        return true
    }

    /// Lower-case, accent-free words.
    public static func tokens(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map(String.init)
    }

    static func dominant(_ values: [String]) -> String? {
        guard !values.isEmpty else { return nil }
        let counts = Dictionary(values.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
    }
}

// MARK: Weekly results and big rises

/// What the Worker found for one watched item on its weekly run.
public struct PossessionEbayWatchResult: Codable, Equatable, Sendable {
    public var id: UUID
    public var median: Decimal?
    public var p25: Decimal?
    public var p75: Decimal?
    public var count: Int
    public var currency: String?
    public var checkedAt: Date

    public init(id: UUID, median: Decimal?, p25: Decimal? = nil, p75: Decimal? = nil, count: Int, currency: String? = "EUR",
                checkedAt: Date) {
        self.id = id
        self.median = median
        self.p25 = p25
        self.p75 = p75
        self.count = count
        self.currency = currency
        self.checkedAt = checkedAt
    }
}

/// "<item>: eBay price up over 50%" (no amounts, ever).
public struct PossessionRiseAlert: Equatable, Sendable {
    public var itemId: UUID
    public var name: String

    public var text: String { "\(name): eBay price up over 50%" }
}

/// One entry of `PUT /inventory/ebay-watch`: the match only.
public struct PossessionEbayWatch: Codable, Equatable, Sendable {
    public var id: UUID
    public var q: String
    public var epid: String?
    public var gtin: String?
    public var categoryId: String?
    public var exclude: [String]
    public var condition: String
    public var min: Decimal?
    public var max: Decimal?
    public var marketplace: String

    public init(id: UUID, _ m: PossessionEbayMatch) {
        self.id = id
        q = m.query
        epid = m.epid
        gtin = m.gtin
        categoryId = m.categoryId
        exclude = m.exclude
        condition = m.condition.rawValue
        min = m.minPrice
        max = m.maxPrice
        marketplace = m.marketplace
    }
}

public enum PossessionEbayRises {
    /// A rise notifies when the new median is more than 50% above the reference (exactly +50% does not).
    public static func isBigRise(_ new: Decimal, over reference: Decimal) -> Bool {
        reference > 0 && new > reference * Decimal(1.5)
    }
}

extension PossessionFile {
    /// Everything the Worker watches, for the full-list PUT.
    public var ebayWatchList: [PossessionEbayWatch] {
        items.compactMap { i in i.ebayTracking.map { PossessionEbayWatch(id: i.id, $0.match) } }
    }

    /// Applies the weekly results to the tracked items: a new median replaces the value (with its date, kept in the
    /// history); fewer than 3 listings keep the previous value. Returns the items whose price rose over 50% since
    /// the last notification (or acceptance), when their notifications and the global switch are on.
    public mutating func apply(_ results: [PossessionEbayWatchResult]) -> [PossessionRiseAlert] {
        var alerts: [PossessionRiseAlert] = []
        let byId = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.checkedAt >= b.checkedAt ? a : b })
        for i in items.indices {
            guard var t = items[i].ebayTracking, let r = byId[items[i].id] else { continue }
            if let seen = t.checkedAt, r.checkedAt <= seen { continue }
            t.checkedAt = r.checkedAt
            guard let median = r.median, r.count >= PossessionEbayMatcher.minimumListings else {
                t.notEnoughListings = true
                items[i].ebayTracking = t
                continue
            }
            t.notEnoughListings = false
            let currency = (r.currency ?? items[i].currentValue?.currency ?? items[i].currency).uppercased()
            let estimate = PossessionEbayEstimate(median: median, p25: r.p25 ?? median, p75: r.p75 ?? median, count: r.count,
                                                  currency: currency, query: t.match.query, marketplace: t.match.marketplace,
                                                  at: r.checkedAt)
            items[i].currentValue = .accepted(estimate, at: r.checkedAt)
            if !t.history.contains(where: { $0.at == r.checkedAt }) {
                t.history.append(PossessionValuePoint(at: r.checkedAt, value: median))
                t.history.sort { $0.at < $1.at }
                if t.history.count > PossessionEbayTracking.maxHistory { t.history.removeFirst(t.history.count - PossessionEbayTracking.maxHistory) }
            }
            if PossessionEbayRises.isBigRise(median, over: t.riseReference) && t.notifyRises && notifyEbayRises {
                alerts.append(PossessionRiseAlert(itemId: items[i].id, name: items[i].name))
                t.riseReference = median
            }
            items[i].ebayTracking = t
        }
        return alerts
    }
}

// MARK: The Worker

public enum PossessionEbaySearch: Equatable, Sendable {
    case listings([PossessionEbayListing])
    /// The Worker has no eBay keys (503 `not_configured`): the picker says so (the button stays).
    case notConfigured
}

/// Why an eBay search gave nothing, in words the picker shows as "eBay didn't answer: …".
public struct PossessionEbayFailure: Error, Equatable, LocalizedError, Sendable {
    public var reason: String
    public var status: Int?

    public init(_ reason: String, status: Int? = nil) {
        self.reason = reason
        self.status = status
    }

    public var errorDescription: String? { "eBay didn't answer: \(reason)" }

    public static let notConfigured = PossessionEbayFailure(
        "the nowfrog server has no eBay keys (EBAY_CLIENT_ID / EBAY_CLIENT_SECRET are not set).", status: 503)

    /// The message for any error of a search: what the Worker said, the login, the connection.
    public static func from(_ error: Error) -> PossessionEbayFailure {
        if let f = error as? PossessionEbayFailure { return f }
        if let p = error as? PossessionError { return PossessionEbayFailure(p.localizedDescription) }
        switch error as? APIError {
        case .offline?: return PossessionEbayFailure("no connection to the nowfrog server. Check the network and try again.")
        case .unauthorized?: return PossessionEbayFailure("the nowfrog server refused the login. Log in again in Settings › nowfrog.", status: 401)
        case .rejected(let status, let message)?: return PossessionEbayFailure("\(message) (HTTP \(status)).", status: status)
        case .server(let status)?: return PossessionEbayFailure("the nowfrog server had a problem (HTTP \(status)).", status: status)
        case .decoding?: return PossessionEbayFailure("the nowfrog server's answer could not be read. The server may need an update.")
        case nil:
            if error is URLError || (error as NSError).domain == NSURLErrorDomain {
                return PossessionEbayFailure("no connection to the nowfrog server (\(error.localizedDescription)).")
            }
            return PossessionEbayFailure(error.localizedDescription)
        }
    }
}

/// The nowfrog Worker's eBay routes. Only the match is sent (query text, product id, barcode, category, words).
public struct PossessionEbayClient: Sendable {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public static let maxQuery = 120

    /// The text cleaned the way the Worker expects it (one line, at most 120 characters); nil when empty.
    public static func clean(_ query: String) -> String? {
        let q = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return q.isEmpty ? nil : String(q.prefix(maxQuery))
    }

    struct ListingsBody: Decodable {
        var listings: [PossessionEbayListing]?
        var error: String?
    }

    struct ErrorBody: Decodable {
        var error: String?
        /// What eBay itself said (status and message), sent by the Worker with `ebay_error`.
        var detail: String?
    }

    /// The reason a failed search response gives: the Worker's detail (eBay's own message), its error, the status.
    static func failure(_ r: HTTPResponse) -> PossessionEbayFailure {
        let body = try? JSONDecoder().decode(ErrorBody.self, from: r.body)
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return String(t.prefix(300))
        }
        switch r.status {
        case 401, 403:
            return PossessionEbayFailure("the nowfrog server refused the login (HTTP \(r.status)). Log in again in Settings › nowfrog.",
                                         status: r.status)
        case 404:
            return PossessionEbayFailure("the nowfrog server has no eBay search (HTTP 404). Deploy the latest Worker.", status: 404)
        default:
            if body?.error == "not_configured" { return .notConfigured }
            let what = clean(body?.detail) ?? clean(body?.error) ?? "no reason given"
            return PossessionEbayFailure("\(what) (HTTP \(r.status)).", status: r.status)
        }
    }

    /// Current listings for the picker (excludes and the price range are not applied here: Andrea decides).
    /// A failed search throws `PossessionEbayFailure` with the reason the Worker (or eBay through it) gave.
    public func search(_ m: PossessionEbayMatch) async throws -> PossessionEbaySearch {
        var params = ["marketplace": m.marketplace]
        if let q = Self.clean(m.query) { params["q"] = q }
        if let e = m.epid { params["epid"] = e }
        if let g = m.gtin { params["gtin"] = g }
        if let c = m.categoryId { params["categoryId"] = c }
        if m.condition != .any { params["condition"] = m.condition.rawValue }
        guard params["q"] != nil || params["epid"] != nil || params["gtin"] != nil else {
            throw PossessionError.invalid("Type what to search for.")
        }
        let r = try await send("GET", "inventory/ebay-search", query: params, body: nil)
        if let nc = Self.notConfigured(r) { return nc }
        guard (200..<300).contains(r.status) else { throw Self.failure(r) }
        guard let body = try? JSONFileStore.makeDecoder().decode(ListingsBody.self, from: r.body) else {
            throw PossessionEbayFailure("the nowfrog server's answer could not be read (HTTP \(r.status)).", status: r.status)
        }
        return .listings(body.listings ?? [])
    }

    /// Replaces the Worker's watch list (idempotent).
    public func putWatch(_ list: [PossessionEbayWatch]) async throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let r = try await send("PUT", "inventory/ebay-watch", query: [:], body: try e.encode(list))
        try Self.check(r)
    }

    struct ResultsBody: Decodable { var results: [PossessionEbayWatchResult]? }

    public func results() async throws -> [PossessionEbayWatchResult] {
        let r = try await send("GET", "inventory/ebay-watch/results", query: [:], body: nil)
        try Self.check(r)
        guard let body = try? JSONFileStore.makeDecoder().decode(ResultsBody.self, from: r.body) else {
            throw APIError.decoding("eBay results")
        }
        return body.results ?? []
    }

    private func send(_ method: String, _ path: String, query: [String: String], body: Data?) async throws -> HTTPResponse {
        var request = HTTPRequest(method: method, url: try api.url(path, query: query),
                                  headers: ["Accept": "application/json"], body: body)
        if body != nil { request.headers["Content-Type"] = "application/json" }
        switch api.auth {
        case .bearer(let token): request.headers["Authorization"] = "Bearer \(token)"
        case .header(let name, let value): request.headers[name] = value
        case .cookie(let name, let value): request.headers["Cookie"] = "\(name)=\(value)"
        case .none: break
        }
        return try await api.transport.send(request)
    }

    static func notConfigured(_ r: HTTPResponse) -> PossessionEbaySearch? {
        guard r.status == 503, (try? JSONDecoder().decode(ErrorBody.self, from: r.body))?.error == "not_configured" else { return nil }
        return .notConfigured
    }

    static func check(_ r: HTTPResponse) throws {
        switch r.status {
        case 200..<300: return
        case 401, 403: throw APIError.unauthorized
        case 500...: throw APIError.server(status: r.status)
        default: throw APIError.rejected(status: r.status, message: APIClient.message(r.body))
        }
    }
}
