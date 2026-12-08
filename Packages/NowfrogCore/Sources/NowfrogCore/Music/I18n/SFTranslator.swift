import Foundation

/// Spotifrog's dictionaries and translator (`SF/src/core/i18n`): flat keys, `{name}` placeholders, plurals by `count`.
public enum SFMessage: Equatable, Sendable, Decodable {
    case text(String)
    case plural([String: String])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .text(s) } else { self = .plural(try c.decode([String: String].self)) }
    }
}

public enum SFParam: Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    case string(String)
    case number(Double)
    public init(stringLiteral v: String) { self = .string(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(floatLiteral v: Double) { self = .number(v) }
}

public enum SFMessages {
    public static let it: [String: SFMessage] = decode(SFMessagesSource.it)
    public static let en: [String: SFMessage] = decode(SFMessagesSource.en)
    static func decode(_ json: String) -> [String: SFMessage] {
        (try? JSONDecoder().decode([String: SFMessage].self, from: Data(json.utf8))) ?? [:]
    }
}

public enum SFLanguage: String, Sendable, CaseIterable {
    case it, en
    static let defaultLocale: [SFLanguage: String] = [.it: "it-IT", .en: "en-US"]

    /// First phone language that is it or en (iOS preferredLocalizations order), else English; locale canonicalised.
    public static func resolve(_ tags: [String]) -> (language: SFLanguage, locale: String) {
        for tag in tags {
            let parts = tag.replacingOccurrences(of: "_", with: "-").split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard let lang = SFLanguage(rawValue: parts[0].lowercased()) else { continue }
            return (lang, canonical(parts) ?? defaultLocale[lang]!)
        }
        return (.en, defaultLocale[.en]!)
    }

    /// BCP 47 casing (language lower, script title, region upper); nil if a subtag is not valid.
    static func canonical(_ parts: [String]) -> String? {
        var out = [parts[0].lowercased()]
        for p in parts.dropFirst() {
            guard (1...8).contains(p.count), p.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            if p.count == 4, p.allSatisfy(\.isLetter) { out.append(p.prefix(1).uppercased() + p.dropFirst().lowercased()) }
            else if p.count == 2 || (p.count == 3 && p.allSatisfy(\.isNumber)) { out.append(p.uppercased()) }
            else { out.append(p.lowercased()) }
        }
        return out.joined(separator: "-")
    }
}

public struct SFTranslator: Sendable {
    let messages: [String: SFMessage]
    public let locale: String

    public init(messages: [String: SFMessage], locale: String) { self.messages = messages; self.locale = locale }
    public init(language: SFLanguage, locale: String) {
        self.init(messages: language == .it ? SFMessages.it : SFMessages.en, locale: locale)
    }

    public func number(_ n: Double, maxFractionDigits: Int = 3) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: locale)
        f.numberStyle = .decimal
        f.maximumFractionDigits = maxFractionDigits
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    /// Missing key → the key itself; missing parameter → the placeholder stays.
    public func t(_ key: String, _ params: [String: SFParam] = [:]) -> String {
        guard let message = messages[key] else { return key }
        let text: String
        switch message {
        case .text(let s): text = s
        case .plural(let forms):
            var category = "other"
            if case .number(let n)? = params["count"] { category = n == 1 ? "one" : "other" }
            text = forms[category] ?? forms["other"] ?? ""
        }
        guard !params.isEmpty else { return text }
        var out = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "{", let close = text[i...].firstIndex(of: "}") {
                let name = text[text.index(after: i)..<close]
                if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                    switch params[String(name)] {
                    case .string(let s)?: out += s
                    case .number(let n)?: out += number(n)
                    case nil: out += text[i...close]
                    }
                    i = text.index(after: close)
                    continue
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }
}
