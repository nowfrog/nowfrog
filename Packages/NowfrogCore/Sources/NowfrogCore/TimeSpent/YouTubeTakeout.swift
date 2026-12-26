import Foundation

/// The Google Takeout watch history (YouTube & Shorts for Time Spent), parsed with exactly the rules of the PC script
/// `scripts/youtube_takeout.py`: one row per view (video id, watched-at second, a flag for `/shorts/` links); ads
/// ("From Google Ads" / "Da Google Ads"), removed videos (no link), YouTube Music and anything that is not a video
/// (channels, posts) are skipped and counted. Titles and channels are never kept.
public enum YouTubeTakeout {
    public struct Row: Equatable, Hashable, Sendable {
        public var id: String
        public var t: Int
        /// 1 for a `/shorts/` link.
        public var shorts: Int

        public init(_ id: String, _ t: Int, _ shorts: Int) {
            self.id = id
            self.t = t
            self.shorts = shorts
        }
    }

    public struct Parsed: Equatable, Sendable {
        public var rows: [Row] = []
        public var ads = 0
        public var removed = 0
        public var music = 0
        public var other = 0
        public var badDates = 0

        public init() {}
    }

    // MARK: Member names

    /// `(cronologia [delle] visualizzazioni|watch[- ]history).(json|html)` at the end of a path containing "youtube".
    public static func isHistoryMember(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.contains("youtube") else { return false }
        let file = lower.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? lower
        let stems = ["cronologia visualizzazioni", "cronologia delle visualizzazioni", "watch-history", "watch history"]
        return stems.contains { file == $0 + ".json" || file == $0 + ".html" }
    }

    /// The watch-history members of a Takeout zip, JSON first.
    public static func historyMembers(_ names: [String]) -> [String] {
        names.filter(isHistoryMember).sorted { a, b in
            let ja = a.lowercased().hasSuffix(".json") ? 0 : 1, jb = b.lowercased().hasSuffix(".json") ? 0 : 1
            return ja != jb ? ja < jb : a < b
        }
    }

    // MARK: Links

    /// (video id, 1 for a /shorts/ link) from a watch, shorts or youtu.be link; nil for anything else (music,
    /// channels, posts, other sites).
    public static func video(from raw: String?) -> (id: String, shorts: Int)? {
        guard let raw, !raw.isEmpty else { return nil }
        let url = unescape(raw).replacingOccurrences(of: "\\u003d", with: "=")
        guard let m = firstMatch(#"^https?://(?:www\.|m\.)?(youtube\.com|youtu\.be|music\.youtube\.com)(/[^?#]*)?(?:\?([^#]*))?"#, url) else { return nil }
        if url.hasPrefix("https://music.") || url.hasPrefix("http://music.") { return nil }
        let host = m[1] ?? "", path = m[2] ?? "", query = m[3] ?? ""
        var id: String?
        var shorts = 0
        if host == "youtu.be" {
            id = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if path.hasPrefix("/shorts/") {
            id = String(path.dropFirst("/shorts/".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            shorts = 1
        } else if path == "/watch" {
            for kv in query.split(separator: "&", omittingEmptySubsequences: false) where kv.hasPrefix("v=") {
                id = String(kv.dropFirst(2))
            }
        }
        guard let id, isVideoID(id) else { return nil }
        return (id, shorts)
    }

    static func isVideoID(_ s: String) -> Bool {
        s.utf8.count == 11 && s.utf8.allSatisfy { c in
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2D || c == 0x5F
        }
    }

    static func isMusic(header: String?, products: [String]?) -> Bool {
        // the Python precedence: h == "youtube music" or (any product is "youtube music" and h != "youtube")
        let h = (header ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let product = (products ?? []).contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "youtube music" }
        return h == "youtube music" || (product && h != "youtube")
    }

    static func isAd(_ text: String) -> Bool {
        let l = text.lowercased()
        return l.contains("google ads") || l.contains("annunci google")
    }

    // MARK: Dates

    /// ISO 8601 as Python's `datetime.fromisoformat` reads Takeout's JSON times (Z or an offset; none = UTC);
    /// whole seconds (fractions dropped).
    public static func parseISO(_ s: String) -> Int? {
        guard let m = firstMatch(#"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:?\d{2}(?::?\d{2})?)?$"#, s) else { return nil }
        let n = { (i: Int) in Int(m[i] ?? "0") ?? 0 }
        var offset = 0
        if let z = m[8], z != "Z" {
            let sign = z.hasPrefix("-") ? -1 : 1
            let digits = z.dropFirst().filter(\.isNumber)
            let hh = Int(digits.prefix(2)) ?? 0, mm = Int(digits.dropFirst(2).prefix(2)) ?? 0
            offset = sign * (hh * 3600 + mm * 60)
        }
        guard let t = utc(n(1), n(2), n(3), n(4), n(5), n(6)) else { return nil }
        return t - offset
    }

    static let months: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10,
        "nov": 11, "dec": 12,
        "gen": 1, "mag": 5, "giu": 6, "lug": 7, "ago": 8, "set": 9, "ott": 10, "dic": 12,
    ]
    static let zones: [String: Int] = [
        "UTC": 0, "GMT": 0, "CET": 60, "CEST": 120, "WET": 0, "WEST": 60, "BST": 60, "EET": 120, "EEST": 180,
        "EST": -300, "EDT": -240, "CST": -360, "CDT": -300, "MST": -420, "MDT": -360, "PST": -480, "PDT": -420,
    ]

    /// My Activity HTML dates: "Dec 20, 2026, 11:00:00 AM CET" (English) or "20 dic 2026, 11:00:00 CET" (Italian);
    /// zones as abbreviations or "GMT+01:00".
    public static func parseActivityDate(_ text: String) -> Int? {
        let s = text.replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{a0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(?:([A-Za-z]{3,4})\.? (\d{1,2})|(\d{1,2}) ([A-Za-z]{3,4})\.?),? (\d{4}),? (\d{1,2}):(\d{2}):(\d{2})"#
            + #"(?: ?([AaPp])\.? ?[Mm]\.?)? ?([A-Za-z]{2,5})?([+-]\d{1,2}(?::?\d{2})?)?$"#
        guard let m = firstMatch(pattern, s) else { return nil }
        guard let month = months[(m[1] ?? m[4] ?? "").lowercased()], let day = Int(m[2] ?? m[3] ?? "") else { return nil }
        guard let year = Int(m[5] ?? ""), var hour = Int(m[6] ?? ""), let minute = Int(m[7] ?? ""), let sec = Int(m[8] ?? "") else { return nil }
        let ampm = (m[9] ?? "").lowercased()
        if ampm == "p" && hour < 12 { hour += 12 }
        if ampm == "a" && hour == 12 { hour = 0 }
        guard var offset = zones[(m[10] ?? "").uppercased()] else { return nil }
        if let extra = m[11] {
            let sign = extra.hasPrefix("-") ? -1 : 1
            let digits = extra.dropFirst().replacingOccurrences(of: ":", with: "")
            let (hh, mm) = digits.count > 2 ? (Int(digits.dropLast(2)) ?? 0, Int(digits.suffix(2)) ?? 0) : (Int(digits) ?? 0, 0)
            offset += sign * (hh * 60 + mm)
        }
        guard (1...31).contains(day), hour < 24, minute < 60, sec < 60, let t = utc(year, month, day, hour, minute, sec) else { return nil }
        return t - offset * 60
    }

    /// Seconds since 1970 of a UTC date, nil when the day does not exist (31 Feb).
    static func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Int? {
        guard (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 61 else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s)
        guard c.isValidDate(in: cal), let date = cal.date(from: c) else { return nil }
        return Int(date.timeIntervalSince1970)
    }

    // MARK: JSON

    /// The JSON watch history: a top-level array of items, read item by item (a history of years never sits in
    /// memory as one object tree).
    public static func parseJSON(_ data: Data) -> Parsed {
        var p = Parsed()
        forEachTopLevelObject(data) { object in
            guard let item = (try? JSONSerialization.jsonObject(with: object)) as? [String: Any] else {
                p.other += 1
                return
            }
            add(item, to: &p)
        }
        return p
    }

    static func add(_ item: [String: Any], to p: inout Parsed) {
        let details = (item["details"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["name"] }.map { "\($0)" }
        if details.contains(where: isAd) {
            p.ads += 1
            return
        }
        let url = item["titleUrl"] as? String
        let products = (item["products"] as? [Any])?.map { "\($0)" }
        if isMusic(header: item["header"] as? String, products: products) || (url ?? "").hasPrefix("https://music.") {
            p.music += 1
            return
        }
        guard let v = video(from: url) else {
            if let url, !url.isEmpty { p.other += 1 } else { p.removed += 1 }
            return
        }
        guard let t = parseISO((item["time"] as? String) ?? "") else {
            p.badDates += 1
            return
        }
        p.rows.append(Row(v.id, t, v.shorts))
    }

    /// Calls `body` with the bytes of each object directly inside the top-level array (strings and escapes skipped
    /// correctly; a BOM or whitespace before the array is fine).
    static func forEachTopLevelObject(_ data: Data, _ body: (Data) -> Void) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            var depth = 0, start = -1
            var inString = false, escaped = false
            for i in 0..<b.count {
                let c = b[i]
                if inString {
                    if escaped { escaped = false } else if c == 0x5C { escaped = true } else if c == 0x22 { inString = false }
                    continue
                }
                switch c {
                case 0x22: inString = true
                case 0x7B, 0x5B:
                    depth += 1
                    if depth == 2 && c == 0x7B { start = i }
                case 0x7D, 0x5D:
                    if depth == 2 && c == 0x7D && start >= 0 {
                        body(Data(UnsafeBufferPointer(rebasing: b[start...i])))
                        start = -1
                    }
                    depth -= 1
                default: break
                }
            }
        }
    }

    // MARK: HTML

    /// The HTML watch history (My Activity cells).
    public static func parseHTML(_ text: String) -> Parsed {
        var p = Parsed()
        let marker = #"<div class="outer-cell"#
        var cells = text.components(separatedBy: marker)
        guard cells.count > 1 else { return p }
        cells.removeFirst()
        for rest in cells {
            // the cell's own tag must continue `class="outer-cell[^"]*"[^>]*>`
            guard let close = rest.range(of: "\""), let gt = rest[close.upperBound...].range(of: ">") else { continue }
            let cell = String(rest[gt.upperBound...])
            let header = unescape(stripTags(firstMatch(#"<p class="mdl-typography--title"[^>]*>(.*?)<"#, cell)?[1] ?? ""))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let body = firstMatch(#"<div class="content-cell[^"]*mdl-typography--body-1(?![^"]*text-right)[^"]*"[^>]*>(.*?)</div>"#, cell)?[1] else { continue }
            let caption = allMatches(#"<div class="content-cell[^"]*mdl-typography--caption[^"]*"[^>]*>(.*?)</div>"#, cell).joined(separator: " ")
            if isAd(unescape(stripTags(caption, with: " "))) {
                p.ads += 1
                continue
            }
            let url = firstMatch(#"<a href="([^"]+)""#, body)?[1].map(unescape)
            let products = allMatches(#"&emsp;([^<]+)<"#, caption).map(unescape)
            if isMusic(header: header, products: products) || (url ?? "").hasPrefix("https://music.") {
                p.music += 1
                continue
            }
            guard let v = video(from: url) else {
                if let url, !url.isEmpty { p.other += 1 } else { p.removed += 1 }
                continue
            }
            let parts = split(body, pattern: #"<br\s*/?>"#)
                .map { unescape(stripTags($0)).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard let last = parts.last, let t = parseActivityDate(last) else {
                p.badDates += 1
                continue
            }
            p.rows.append(Row(v.id, t, v.shorts))
        }
        return p
    }

    /// The member's bytes (UTF-8, a BOM allowed), as JSON or HTML by its name.
    public static func parse(member name: String, data: Data) -> Parsed {
        if name.lowercased().hasSuffix(".json") { return parseJSON(data) }
        var d = data
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        return parseHTML(String(decoding: d, as: UTF8.self))
    }

    // MARK: Rows

    /// One row per (video, second), the Shorts hint merged; sorted by time, then id.
    public static func dedupe(_ rows: [Row]) -> [Row] {
        var by: [String: Row] = [:]
        for r in rows {
            let key = "\(r.id)|\(r.t)"
            if var old = by[key] {
                old.shorts |= r.shorts
                by[key] = old
            } else {
                by[key] = r
            }
        }
        return by.values.sorted { $0.t != $1.t ? $0.t < $1.t : $0.id < $1.id }
    }

    // MARK: Text helpers

    static func stripTags(_ s: String, with replacement: String = "") -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: replacement, options: .regularExpression)
    }

    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}", "emsp": "\u{2003}",
        "ensp": "\u{2002}", "thinsp": "\u{2009}",
    ]

    /// HTML entities as Python's `html.unescape` reads the ones Takeout writes (named, decimal, hex).
    static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                var value: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    value = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    value = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    value = named[name]
                }
                if let value {
                    out += value
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    /// The groups of the first match (index 0 = the whole match; nil for a group that did not take part).
    static func firstMatch(_ pattern: String, _ s: String) -> [String?]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    static func allMatches(_ pattern: String, _ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let r = m.range(at: 1)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    static func split(_ s: String, pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [s] }
        let ns = s as NSString
        var out: [String] = []
        var at = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            at = m.range.location + m.range.length
        }
        out.append(ns.substring(from: at))
        return out
    }
}
