import Foundation

/// Dates as feeds write them: RFC 822 (RSS, with its many variants) and ISO 8601 (Atom, JSON Feed, Dublin Core).
/// Hand-parsed so the result never depends on the device's locale or on platform formatter quirks.
public enum FeedDates {
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static let zones: [String: Int] = [
        "GMT": 0, "UT": 0, "UTC": 0, "Z": 0,
        "EST": -5 * 60, "EDT": -4 * 60, "CST": -6 * 60, "CDT": -5 * 60,
        "MST": -7 * 60, "MDT": -6 * 60, "PST": -8 * 60, "PDT": -7 * 60,
        "CET": 60, "CEST": 120, "BST": 60, "IST": 330, "JST": 540, "AEST": 600, "AEDT": 660,
    ]

    public static func parse(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let first = s.first, first.isNumber, s.count >= 10, s[s.index(s.startIndex, offsetBy: 4)] == "-" {
            return iso(s)
        }
        return rfc822(s)
    }

    // MARK: ISO 8601

    static func iso(_ s: String) -> Date? {
        let chars = Array(s)
        var i = 0
        func number(_ n: Int) -> Int? {
            guard i + n <= chars.count else { return nil }
            var v = 0
            for k in 0..<n {
                guard let d = chars[i + k].wholeNumberValue, chars[i + k].isASCII else { return nil }
                v = v * 10 + d
            }
            i += n
            return v
        }
        func eat(_ c: Character) -> Bool {
            if i < chars.count && chars[i] == c { i += 1; return true }
            return false
        }
        guard let y = number(4), eat("-"), let mo = number(2), eat("-"), let d = number(2) else { return nil }
        var h = 0, mi = 0, sec = 0
        var fraction = 0.0
        var offset = 0
        if i < chars.count && (chars[i] == "T" || chars[i] == "t" || chars[i] == " ") {
            i += 1
            guard let hh = number(2), eat(":"), let mm = number(2) else { return nil }
            h = hh; mi = mm
            if eat(":") {
                guard let ss = number(2) else { return nil }
                sec = ss
                if eat(".") || eat(",") {
                    var digits = ""
                    while i < chars.count, chars[i].isASCII, chars[i].isNumber { digits.append(chars[i]); i += 1 }
                    fraction = Double("0." + digits) ?? 0
                }
            }
            while i < chars.count && chars[i] == " " { i += 1 }
            if i < chars.count {
                if chars[i] == "Z" || chars[i] == "z" {
                    i += 1
                } else if chars[i] == "+" || chars[i] == "-" {
                    let sign = chars[i] == "-" ? -1 : 1
                    i += 1
                    guard let oh = number(2) else { return nil }
                    _ = eat(":")
                    let om = number(2) ?? 0
                    offset = sign * (oh * 60 + om)
                } else {
                    return nil
                }
            }
        }
        guard i == chars.count else { return nil }
        return build(y, mo, d, h, mi, sec, offsetMinutes: offset).map { $0.addingTimeInterval(fraction) }
    }

    // MARK: RFC 822

    static func rfc822(_ s: String) -> Date? {
        var text = s
        // Drop the weekday ("Tue," / "Tuesday,").
        if let comma = text.firstIndex(of: ","), text[..<comma].allSatisfy(\.isLetter) {
            text = String(text[text.index(after: comma)...])
        }
        let tokens = text.replacingOccurrences(of: "-", with: " ", options: [], range: nil)
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)
        // Re-attach a numeric zone whose sign we just split off: "... 10:00:00 0500" loses its "-" above.
        guard tokens.count >= 4 else { return nil }
        guard let day = Int(tokens[0]),
              let month = months.firstIndex(where: { tokens[1].lowercased().hasPrefix($0) }),
              var year = Int(tokens[2]) else { return nil }
        if year < 100 { year += year < 70 ? 2000 : 1900 }
        let time = tokens[3].split(separator: ":").map { Int($0) }
        guard time.count >= 2, time.allSatisfy({ $0 != nil }) else { return nil }
        let h = time[0]!, mi = time[1]!, sec = time.count > 2 ? time[2]! : 0
        var offset = 0
        if tokens.count >= 5 {
            let z = tokens[4]
            if let named = zones[z.uppercased()] {
                offset = named
            } else if let signed = numericZone(z, original: s) {
                offset = signed
            } else {
                return nil
            }
        }
        return build(year, month + 1, day, h, mi, sec, offsetMinutes: offset)
    }

    /// "+0100" / "0100" (its "-" was split off with the date dashes; recover it from the original text).
    private static func numericZone(_ z: String, original: String) -> Int? {
        var digits = z
        var sign = 1
        if digits.hasPrefix("+") { digits.removeFirst() } else if digits.hasPrefix("-") { sign = -1; digits.removeFirst() }
        else if original.contains("-" + z) { sign = -1 }
        digits = digits.replacingOccurrences(of: ":", with: "")
        guard digits.count == 4, let v = Int(digits) else { return nil }
        return sign * ((v / 100) * 60 + v % 100)
    }

    private static func build(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int, offsetMinutes: Int) -> Date? {
        guard (1...12).contains(mo), (1...31).contains(d), (0...24).contains(h), (0...59).contains(mi), (0...60).contains(s) else { return nil }
        guard let date = utc.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s)) else { return nil }
        return date.addingTimeInterval(-Double(offsetMinutes) * 60)
    }
}
