import Foundation

/// LinkedIn read on the phone: LinkedIn answers anything that is not a signed-in browser with HTTP 999 (the Worker
/// included, checked 2026-12-24), so the app reads the owner's own numbers with the owner's own LinkedIn sign-in (a
/// web data store of its own on the phone). The cookies go only to linkedin.com, through a session that keeps no
/// cookies; they are never logged, written to a file or sent to the nowfrog Worker. Only the numbers are posted
/// (`POST /presence/readings/linkedin`).
public enum LinkedInPhoneError: Error, Equatable, Sendable, LocalizedError {
    /// LinkedIn refused the session (401/403) or sent the login page: sign in again.
    case signedOut
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .signedOut: return "LinkedIn signed you out. Sign in again from Presence."
        case .unexpected(let why): return "LinkedIn: \(why)"
        }
    }
}

public enum LinkedInPhone {
    /// The networkinfo answer is a few KB.
    public static let maxBytes = 1_000_000
    /// The cookie that exists only while signed in.
    public static let sessionCookie = "li_at"
    /// Its value (quotes removed) is the CSRF token LinkedIn's own web app sends.
    public static let csrfCookie = "JSESSIONID"

    /// The profile name, also from a pasted link (`linkedin.com/in/<name>?utm_…`), without "@" or a trailing "/".
    public static func slug(_ handle: String) -> String {
        var s = PresencePlatform.linkedin.normalizedHandle(handle)
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasPrefix("@") { s.removeFirst() }
        return s
    }

    /// One path segment: an already encoded name is not encoded twice.
    private static func segment(_ slug: String) -> String {
        let raw = slug.removingPercentEncoding ?? slug
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    /// LinkedIn's own web app reads the followers and connections of a profile here.
    public static func networkInfoURL(slug: String) -> URL {
        URL(string: "https://www.linkedin.com/voyager/api/identity/profiles/\(segment(slug))/networkinfo")!
    }

    /// The profile page (the fallback when the JSON answer fails).
    public static func profileURL(slug: String) -> URL {
        URL(string: "https://www.linkedin.com/in/\(segment(slug))/")!
    }

    /// The headers LinkedIn's web app sends with the owner's cookies; nil without the CSRF cookie.
    public static func headers(cookies: [String: String]) -> [String: String]? {
        guard let jsession = cookies[csrfCookie], !jsession.isEmpty else { return nil }
        let csrf = jsession.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return [
            "Cookie": cookies.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "),
            "csrf-token": csrf,
            "x-restli-protocol-version": "2.0.0",
            "accept": "application/vnd.linkedin.normalized+json+2.1",
            "x-li-lang": "en_US",
            "User-Agent": SavedArchiver.browserAgent,
        ]
    }

    /// LinkedIn's sign-in, sign-up, checkpoint and auth-wall pages.
    public static func isLoginPage(_ url: String) -> Bool {
        url.range(of: #"linkedin\.com/(login|authwall|checkpoint|uas/login|signup)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The profile page as the signed-in web view showed it (its address and text): the numbers on it, nil when it
    /// shows none, `.signedOut` when LinkedIn sent its login page instead.
    public static func pageReading(slug: String, url: String, text: String) throws -> ScopusPhoneReading? {
        if isLoginPage(url) { throw LinkedInPhoneError.signedOut }
        let metrics = LinkedInParse.pageText(text)
        return metrics.isEmpty ? nil : ScopusPhoneReading(handle: slug, metrics: metrics, papers: nil)
    }

    private static func header(_ response: HTTPResponse, _ name: String) -> String? {
        response.headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The numbers of a networkinfo answer; `.signedOut` when the session was refused, `.unexpected` otherwise.
    public static func check(_ response: HTTPResponse) throws -> [String: Double] {
        switch response.status {
        case 200..<300:
            if (try? JSONSerialization.jsonObject(with: response.body)) == nil {
                let text = String(decoding: response.body.prefix(200_000), as: UTF8.self)
                if text.range(of: #"/(uas/)?login|authwall|session_redirect"#, options: .regularExpression) != nil { throw LinkedInPhoneError.signedOut }
                throw LinkedInPhoneError.unexpected("LinkedIn answered with something that is not JSON")
            }
            return try LinkedInParse.networkInfo(response.body)
        case 300..<400:
            if let location = header(response, "Location"), isLoginPage(location) || location.hasPrefix("/login") || location.hasPrefix("/authwall") {
                throw LinkedInPhoneError.signedOut
            }
            throw LinkedInPhoneError.unexpected("HTTP \(response.status)")
        case 401, 403:
            throw LinkedInPhoneError.signedOut
        case 429:
            throw LinkedInPhoneError.unexpected("LinkedIn asked to slow down (HTTP 429)")
        case 999:
            throw LinkedInPhoneError.unexpected("LinkedIn refused the request (HTTP 999)")
        default:
            throw LinkedInPhoneError.unexpected("HTTP \(response.status)")
        }
    }
}

/// LinkedIn's answers → Presence metrics (`followers`, `connections`, the Worker's keys).
public enum LinkedInParse {
    private static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber, !(v is Bool) { return n.doubleValue }
        return nil
    }

    /// The first value of `key` in `value`, depth first, at most `depth` levels down.
    private static func find(_ key: String, in value: Any?, depth: Int = 6) -> Double? {
        guard depth > 0 else { return nil }
        if let o = value as? [String: Any] {
            if let n = number(o[key]) { return n }
            for k in o.keys.sorted() { if let n = find(key, in: o[k], depth: depth - 1) { return n } }
        } else if let a = value as? [Any] {
            for item in a { if let n = find(key, in: item, depth: depth - 1) { return n } }
        }
        return nil
    }

    /// The networkinfo JSON, normalized (`data` + `included`) or plain: `followersCount` (else the following info's
    /// `followerCount`) and `connectionsCount`.
    public static func networkInfo(_ data: Data) throws -> [String: Double] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LinkedInPhoneError.unexpected("LinkedIn answered with something that is not JSON")
        }
        // Where to look, most specific first: the answer's own entity, the entities it includes, the whole answer.
        let places: [Any?] = [root["data"], root["included"], root]
        func first(_ keys: [String]) -> Double? {
            for key in keys { for place in places { if let n = find(key, in: place) { return n } } }
            return nil
        }
        var m: [String: Double] = [:]
        m["followers"] = first(["followersCount", "followerCount"])
        m["connections"] = first(["connectionsCount"])
        guard !m.isEmpty else { throw LinkedInPhoneError.unexpected("no followers or connections in LinkedIn's answer") }
        return m
    }

    /// "1,234 followers", "500+ connections", "1.2K followers", Italian "1.234 follower", "Oltre 500 collegamenti":
    /// the first of each on the profile page's text. Empty when the page shows neither.
    public static func pageText(_ text: String) -> [String: Double] {
        // Digits with "." or "," (or a no-break space) between groups; never across a line break.
        let number = #"([0-9][0-9.,\x{00A0}\x{202F}]*[KkMm]?\+?)[ \t\x{00A0}]*"#
        var m: [String: Double] = [:]
        if let v = firstCount(text, number + #"followers?\b"#) { m["followers"] = v }
        if let v = firstCount(text, number + #"(connections?|collegament[io])\b"#) { m["connections"] = v }
        return m
    }

    private static func firstCount(_ text: String, _ pattern: String) -> Double? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return count(ns.substring(with: match.range(at: 1)))
    }

    /// As the Worker's `parseCount`: "1,234" / "1.234" → 1234, "1.2K" → 1200, "500+" → 500.
    static func count(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("+") { s.removeLast() }
        s = s.filter { !$0.isWhitespace }
        var suffix: Double = 1
        if let last = s.last, "kKmM".contains(last) {
            suffix = "kK".contains(last) ? 1e3 : 1e6
            s.removeLast()
            guard let v = Double(s.replacingOccurrences(of: ",", with: ".")) else { return nil }
            return (v * suffix).rounded()
        }
        // Separators before groups of three digits are thousands separators.
        let digits = s.replacingOccurrences(of: #"[.,](?=\d{3}(\D|$))"#, with: "", options: .regularExpression)
        return Double(digits)
    }
}

/// Reads the owner's LinkedIn numbers with the owner's cookies, through a transport that keeps no cookies.
public struct LinkedInPhoneClient: Sendable {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    /// The reading to post (the handle is the profile name). Throws `.signedOut` when LinkedIn refused the session.
    public func read(handle: String, cookies: [String: String]) async throws -> ScopusPhoneReading {
        let slug = LinkedInPhone.slug(handle)
        guard !slug.isEmpty else { throw LinkedInPhoneError.unexpected("no profile name set") }
        guard let headers = LinkedInPhone.headers(cookies: cookies) else {
            throw LinkedInPhoneError.unexpected("the sign-in has no CSRF cookie")
        }
        let request = HTTPRequest(method: "GET", url: LinkedInPhone.networkInfoURL(slug: slug), headers: headers, maxBytes: LinkedInPhone.maxBytes)
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as HTTPLimitError {
            throw LinkedInPhoneError.unexpected(error.localizedDescription)
        }
        return ScopusPhoneReading(handle: slug, metrics: try LinkedInPhone.check(response), papers: nil)
    }
}

/// What the phone last managed with LinkedIn, as the card needs it.
public enum LinkedInPhoneState: Equatable, Sendable {
    /// Not signed in to LinkedIn on this phone.
    case signedOut
    case idle
    case reading
    case updated(Date)
    /// LinkedIn refused the session or sent its login page.
    case expired
    case failed(String)
}

/// How the LinkedIn card speaks: the Worker is always blocked, the phone reads it when signed in.
public enum PresenceLinkedIn {
    /// The Worker's "LinkedIn blocks…" (or a bare 999).
    public static func isServerBlock(_ reason: String) -> Bool {
        reason.range(of: #"LinkedIn blocks|HTTP 999\b"#, options: .regularExpression) != nil
    }

    public static func needsSignIn(_ phone: LinkedInPhoneState) -> Bool {
        phone == .signedOut || phone == .expired
    }

    public static func signInTitle(_ phone: LinkedInPhoneState) -> String {
        phone == .expired ? "Sign In Again" : "Sign In to LinkedIn"
    }

    /// The calm grey line for the LinkedIn card, or nil when the card should say what it normally says.
    public static func quietLine(_ snapshots: [PresenceSnapshot], phone: LinkedInPhoneState, dayLabel: (String) -> String) -> String? {
        let good = PresenceTrends.latestGood(snapshots, .linkedin)
        let last = good.map { " · last value from \(dayLabel($0.day))" } ?? ""
        switch phone {
        case .signedOut: return "Sign in to LinkedIn to update automatically" + last
        case .expired: return "LinkedIn signed you out · sign in again to update" + last
        case .failed(let why): return "Couldn't update from your iPhone: \(why)"
        case .idle, .reading, .updated: break
        }
        if let good, good.reading.isFromPhone { return "Updated from your iPhone · \(dayLabel(good.day))" }
        switch PresenceTrends.state(snapshots, .linkedin, handle: nil) {
        case .measured(_, let problem?) where isServerBlock(problem), .unavailable(_, let problem) where isServerBlock(problem):
            return "LinkedIn blocks the server · your iPhone updates it"
        default:
            return nil
        }
    }
}
