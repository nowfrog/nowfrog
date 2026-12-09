import Foundation

/// A market price from the quote source.
public struct FinanceQuote: Equatable, Sendable {
    public var symbol: String
    public var price: Decimal
    public var currency: String
    public var at: Date?
}

/// Reading amounts as people, banks and Shortcuts write them, the ECB rates feed, and market quotes.
public enum FinanceParse {
    static let symbols: [(String, String)] = [("€", "EUR"), ("US$", "USD"), ("$", "USD"), ("£", "GBP"), ("¥", "JPY"), ("₣", "CHF")]

    /// "€12,50", "1.234,56 €", "$1,234.56", "CHF 7.00", "-3,20", "(5.00)" → value and currency when written.
    /// A single separator followed by exactly three digits is a thousands separator ("1,234"); otherwise the last
    /// separator is the decimal one.
    public static func amount(_ text: String) -> (value: Decimal, currency: String?)? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var currency: String?
        for (symbol, code) in symbols where s.contains(symbol) {
            currency = code
            s = s.replacingOccurrences(of: symbol, with: "")
            break
        }
        // Three-letter codes before or after the number.
        let letters = s.filter { $0.isLetter }
        if !letters.isEmpty {
            guard letters.count == 3, currency == nil else { return nil }
            let code = String(letters).uppercased()
            guard code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else { return nil }
            currency = code
            s = String(s.filter { !$0.isLetter })
        }
        var negative = false
        s = s.replacingOccurrences(of: "\u{2212}", with: "-")      // minus sign
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast())
        }
        s = String(s.filter { !$0.isWhitespace && $0 != "'" && $0 != "\u{00A0}" && $0 != "\u{202F}" })
        if s.hasPrefix("-") {
            negative.toggle()
            s.removeFirst()
        } else if s.hasPrefix("+") {
            s.removeFirst()
        }
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }) else { return nil }
        guard let normalized = normalizeNumber(s), let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }
        return (negative ? -value : value, currency)
    }

    /// Digits with "." and "," → a plain "1234.56", or nil when the separators make no sense.
    static func normalizeNumber(_ s: String) -> String? {
        let dots = s.filter { $0 == "." }.count
        let commas = s.filter { $0 == "," }.count
        guard s.first?.isNumber == true || s.first == "." || s.first == "," else { return nil }
        func groupsValid(_ integer: Substring, sep: Character) -> Bool {
            let parts = integer.split(separator: sep, omittingEmptySubsequences: false)
            guard let first = parts.first, !first.isEmpty, first.count <= 3 else { return false }
            return parts.dropFirst().allSatisfy { $0.count == 3 }
        }
        if dots > 0 && commas > 0 {
            guard let lastDot = s.lastIndex(of: "."), let lastComma = s.lastIndex(of: ",") else { return nil }
            let (decimal, group): (Character, Character) = lastDot > lastComma ? (".", ",") : (",", ".")
            guard s.filter({ $0 == decimal }).count == 1, let d = s.lastIndex(of: decimal) else { return nil }
            let integer = s[s.startIndex..<d]
            guard groupsValid(integer, sep: group) else { return nil }
            return integer.replacingOccurrences(of: String(group), with: "") + "." + s[s.index(after: d)...]
        }
        if dots == 0 && commas == 0 { return s }
        let sep: Character = dots > 0 ? "." : ","
        let count = max(dots, commas)
        if count > 1 {
            guard groupsValid(Substring(s), sep: sep) else { return nil }
            return s.replacingOccurrences(of: String(sep), with: "")
        }
        let parts = s.split(separator: sep, omittingEmptySubsequences: false)
        if parts[1].count == 3 && !parts[0].isEmpty && parts[0].count <= 3 && parts[0] != "0" {
            return String(parts[0] + parts[1])
        }
        return (parts[0].isEmpty ? "0" : String(parts[0])) + "." + parts[1]
    }

    // MARK: ECB

    /// The ECB daily reference rates (`eurofxref-daily.xml`). Nil when the document has no rates.
    public static func ecb(_ data: Data, fetchedAt: Date) -> FinanceRates? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var day: String?
        var rates: [String: Decimal] = [:]
        for tag in text.components(separatedBy: "<Cube").dropFirst() {
            let body = tag.prefix { $0 != ">" }
            if let time = attribute("time", in: body) { day = time }
            if let currency = attribute("currency", in: body), let rate = attribute("rate", in: body),
               let value = Decimal(string: rate, locale: Locale(identifier: "en_US_POSIX")), value > 0 {
                rates[currency.uppercased()] = value
            }
        }
        guard let day, !rates.isEmpty else { return nil }
        return FinanceRates(day: day, perEUR: rates, fetchedAt: fetchedAt)
    }

    static func attribute(_ name: String, in tag: Substring) -> String? {
        for quote in ["'", "\""] {
            guard let start = tag.range(of: "\(name)=\(quote)") else { continue }
            let rest = tag[start.upperBound...]
            guard let end = rest.firstIndex(of: Character(quote)) else { continue }
            return String(rest[..<end])
        }
        return nil
    }

    // MARK: Market quotes (Yahoo Finance chart API)

    private struct Chart: Decodable {
        struct Body: Decodable { let result: [Result]? }
        struct Result: Decodable { let meta: Meta }
        struct Meta: Decodable {
            let currency: String?
            let symbol: String
            let regularMarketPrice: Double?
            let regularMarketTime: Double?
        }
        let chart: Body
    }

    public static func yahooQuote(_ data: Data) -> FinanceQuote? {
        guard let chart = try? JSONDecoder().decode(Chart.self, from: data), let meta = chart.chart.result?.first?.meta,
              let raw = meta.regularMarketPrice, raw.isFinite, raw > 0,
              var price = Decimal(string: String(raw), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var currency = (meta.currency ?? "EUR")
        if currency == "GBp" || currency == "GBX" {
            price /= 100
            currency = "GBP"
        }
        return FinanceQuote(symbol: meta.symbol, price: FinanceMath.round(price, scale: 4), currency: currency.uppercased(),
                            at: meta.regularMarketTime.map { Date(timeIntervalSince1970: $0) })
    }

    private struct Search: Decodable {
        struct Quote: Decodable { let symbol: String? }
        let quotes: [Quote]?
    }

    /// The first symbol a search (by ISIN or name) returns.
    public static func yahooSymbol(_ data: Data) -> String? {
        (try? JSONDecoder().decode(Search.self, from: data))?.quotes?.compactMap(\.symbol).first
    }

    public static func yahooChartURL(_ symbol: String) -> URL? {
        let s = symbol.trimmingCharacters(in: .whitespaces).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard !s.isEmpty else { return nil }
        return URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(s)?range=1d&interval=1d")
    }

    public static func yahooSearchURL(_ query: String) -> URL? {
        var c = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search")
        c?.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "quotesCount", value: "3"),
                         URLQueryItem(name: "newsCount", value: "0")]
        return c?.url
    }

    public static let ecbURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
}
