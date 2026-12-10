import Foundation

/// Google Scholar read on the phone: Google answers the Worker's Cloudflare addresses 403 even for a valid profile
/// (checked 2026-12-10), while a phone on a home or mobile line gets the page. The app fetches the public profile
/// page like mobile Safari and posts the HTML to the Worker (`POST /presence/readings/scholar`), which parses it with
/// the same tested parsers as its own run and stores the reading and the papers.
public enum ScholarPhoneError: Error, Equatable, Sendable, LocalizedError {
    /// Google showed its "unusual traffic" captcha (to the phone, or the page the Worker received).
    case captcha
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .captcha: return PresenceScholar.captchaLine
        case .unexpected(let why): return "Google Scholar: \(why)"
        }
    }
}

/// The profile page as the phone received it.
public struct ScholarPhonePage: Equatable, Sendable {
    public var id: String
    public var html: Data

    public init(id: String, html: Data) {
        self.id = id
        self.html = html
    }
}

public enum ScholarPhone {
    /// A profile page with 100 papers is about 150 KB; the Worker accepts up to 1.5 MB.
    public static let maxBytes = 1_500_000
    /// Mobile Safari (Safari 26 keeps the OS version at 18_x in its user agent).
    public static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) " +
        "Version/26.0 Mobile/15E148 Safari/604.1"

    /// The Scholar user id, also from a pasted link or its `citations?user=…&hl=…` tail.
    public static func userId(_ handle: String) -> String {
        PresencePlatform.scholar.normalizedHandle(handle)
    }

    /// The first 100 rows of the publications table, in English (what the Worker's parsers expect).
    public static func pageURL(id: String) -> URL {
        var c = URLComponents(string: "https://scholar.google.com/citations")!
        c.queryItems = [URLQueryItem(name: "user", value: id), URLQueryItem(name: "hl", value: "en"),
                        URLQueryItem(name: "cstart", value: "0"), URLQueryItem(name: "pagesize", value: "100")]
        return c.url!
    }

    static func isCaptcha(_ text: String) -> Bool {
        text.range(of: #"gs_captcha|unusual traffic|not a robot"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The page's bytes when it is a profile page; throws `.captcha` or `.unexpected` otherwise.
    public static func check(_ response: HTTPResponse) throws -> Data {
        let text = String(decoding: response.body, as: UTF8.self)
        if response.status == 429 || isCaptcha(text) { throw ScholarPhoneError.captcha }
        guard (200..<300).contains(response.status) else { throw ScholarPhoneError.unexpected("HTTP \(response.status)") }
        guard text.contains("gsc_prf_in") || text.contains("gsc_a_tr") else {
            throw ScholarPhoneError.unexpected("Google answered with something that is not a Scholar profile page")
        }
        return response.body
    }
}

/// Fetches the owner's public Scholar profile page from the phone (no nowfrog credentials go to Google).
public struct ScholarPhoneClient: Sendable {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func fetch(handle: String) async throws -> ScholarPhonePage {
        let id = ScholarPhone.userId(handle)
        let request = HTTPRequest(method: "GET", url: ScholarPhone.pageURL(id: id), headers: [
            "User-Agent": ScholarPhone.userAgent,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en-US,en;q=0.9",
        ], maxBytes: ScholarPhone.maxBytes)
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as HTTPLimitError {
            throw ScholarPhoneError.unexpected(error.localizedDescription)
        }
        return ScholarPhonePage(id: id, html: try ScholarPhone.check(response))
    }
}

/// How the Scholar card speaks when the Worker is blocked and the phone reads Scholar instead.
public enum PresenceScholar {
    public static let captchaLine = "Google asked for a captcha; open Scholar once in Safari"

    /// The Worker's 403/429: Google blocks Cloudflare's addresses.
    public static func isServerBlock(_ reason: String) -> Bool {
        reason.range(of: #"HTTP (403|429)\b"#, options: .regularExpression) != nil
    }

    /// The calm grey line for the Scholar card, or nil when the card should say what it normally says.
    public static func quietLine(_ snapshots: [PresenceSnapshot], captcha: Bool, dayLabel: (String) -> String) -> String? {
        if captcha { return captchaLine }
        let good = PresenceTrends.latestGood(snapshots, .scholar)
        switch PresenceTrends.state(snapshots, .scholar, handle: nil) {
        case .measured(let day, let problem):
            if let problem, !isServerBlock(problem) { return nil }
            if good?.reading.isFromPhone == true { return "Updated from your iPhone · \(dayLabel(day))" }
            return problem == nil ? nil : "Google Scholar blocks the server · your iPhone updates it · last value from \(dayLabel(day))"
        case .unavailable(_, let reason):
            return isServerBlock(reason) ? "Google Scholar blocks the server · your iPhone updates it" : nil
        case .hidden, .waiting:
            return nil
        }
    }
}
