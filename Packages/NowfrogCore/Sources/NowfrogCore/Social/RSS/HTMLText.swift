import Foundation

/// One piece of an article as the reader view shows it.
public enum ReaderBlock: Equatable, Hashable, Sendable {
    case heading(String)
    case paragraph(String)
    case quote(String)
    case bullet(String)
    case image(URL, alt: String)
}

/// A forgiving HTML reader for feed content: readable text, reader blocks, images, entities.
public enum HTMLText {
    // MARK: Tokens

    enum Token: Equatable {
        case text(String)
        case open(String, [String: String])
        case close(String)
    }

    private static let rawTextTags: Set<String> = ["script", "style", "noscript", "template", "svg", "iframe"]

    static func tokenize(_ html: String) -> [Token] {
        let c = Array(html)
        var tokens: [Token] = []
        var text = ""
        var i = 0
        func flushText() {
            if !text.isEmpty { tokens.append(.text(decodeEntities(text))); text = "" }
        }
        while i < c.count {
            guard c[i] == "<", i + 1 < c.count else { text.append(c[i]); i += 1; continue }
            let next = c[i + 1]
            if next == "!" || next == "?" {
                flushText()
                if i + 3 < c.count && c[i + 2] == "-" && c[i + 3] == "-" {
                    i = find(c, "-->", from: i + 4).map { $0 + 3 } ?? c.count
                } else if let gt = c[i...].firstIndex(of: ">") {
                    i = gt + 1
                } else {
                    i = c.count
                }
                continue
            }
            let closing = next == "/"
            var j = i + (closing ? 2 : 1)
            guard j < c.count, c[j].isLetter else { text.append(c[i]); i += 1; continue }
            flushText()
            var name = ""
            while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == ":" || c[j] == "-" { name.append(c[j]); j += 1 }
            name = name.lowercased()
            var attrs: [String: String] = [:]
            // Attributes until '>'.
            while j < c.count && c[j] != ">" {
                if c[j].isWhitespace || c[j] == "/" { j += 1; continue }
                var key = ""
                while j < c.count, !c[j].isWhitespace, c[j] != "=", c[j] != ">", c[j] != "/" {
                    key.append(c[j]); j += 1
                }
                if key.isEmpty { j += 1; continue }
                while j < c.count && c[j].isWhitespace { j += 1 }
                var value = ""
                if j < c.count && c[j] == "=" {
                    j += 1
                    while j < c.count && c[j].isWhitespace { j += 1 }
                    if j < c.count && (c[j] == "\"" || c[j] == "'") {
                        let q = c[j]
                        j += 1
                        while j < c.count && c[j] != q { value.append(c[j]); j += 1 }
                        j += 1
                    } else {
                        while j < c.count, !c[j].isWhitespace, c[j] != ">" { value.append(c[j]); j += 1 }
                    }
                }
                attrs[key.lowercased()] = decodeEntities(value)
            }
            i = min(j + 1, c.count)
            if closing {
                tokens.append(.close(name))
            } else {
                tokens.append(.open(name, attrs))
                if rawTextTags.contains(name) {
                    // Skip to the matching close tag.
                    let end = findCaseInsensitive(c, "</\(name)", from: i) ?? c.count
                    i = c[end...].firstIndex(of: ">").map { $0 + 1 } ?? c.count
                    tokens.append(.close(name))
                }
            }
        }
        flushText()
        return tokens
    }

    private static func find(_ c: [Character], _ needle: String, from: Int) -> Int? {
        let n = Array(needle)
        guard n.count > 0, from <= c.count - n.count else { return nil }
        var i = from
        while i <= c.count - n.count {
            if Array(c[i..<(i + n.count)]) == n { return i }
            i += 1
        }
        return nil
    }

    private static func findCaseInsensitive(_ c: [Character], _ needle: String, from: Int) -> Int? {
        let n = Array(needle.lowercased())
        guard n.count > 0, from <= c.count - n.count else { return nil }
        var i = from
        while i <= c.count - n.count {
            var ok = true
            for k in 0..<n.count where Character(c[i + k].lowercased()) != n[k] { ok = false; break }
            if ok { return i }
            i += 1
        }
        return nil
    }

    // MARK: Text

    private static let blockTags: Set<String> = [
        "p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "tr", "table", "section",
        "article", "header", "footer", "figure", "figcaption", "pre", "hr", "dd", "dt", "dl", "aside", "main", "nav",
    ]

    /// Readable text: one line per block, whitespace collapsed, scripts and styles dropped.
    public static func plainText(_ html: String) -> String {
        var out = ""
        for t in tokenize(html) {
            switch t {
            case .text(let s): out += s
            case .open(let name, _), .close(let name):
                if rawTextTags.contains(name) { continue }
                if blockTags.contains(name) { out += "\n" }
            }
        }
        return out.split(separator: "\n", omittingEmptySubsequences: true)
            .map { collapse(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func collapse(_ s: String) -> String {
        var out = ""
        var space = false
        for ch in s {
            if ch.isWhitespace {
                space = true
            } else {
                if space && !out.isEmpty { out.append(" ") }
                space = false
                out.append(ch)
            }
        }
        return out
    }

    // MARK: Reader blocks

    private enum Kind { case paragraph, heading, quote, bullet }

    public static func blocks(_ html: String, base: URL?) -> [ReaderBlock] {
        if !html.contains("<") {
            return decodeEntities(html).replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n\n")
                .map(collapse)
                .filter { !$0.isEmpty }
                .map { .paragraph($0) }
        }
        var out: [ReaderBlock] = []
        var kinds: [Kind] = [.paragraph]
        var current = ""
        func flush() {
            let t = collapse(current)
            current = ""
            guard !t.isEmpty else { return }
            switch kinds.last ?? .paragraph {
            case .paragraph: out.append(.paragraph(t))
            case .heading: out.append(.heading(t))
            case .quote: out.append(.quote(t))
            case .bullet: out.append(.bullet(t))
            }
        }
        for t in tokenize(html) {
            switch t {
            case .text(let s):
                current += s
            case .open(let name, let attrs):
                if rawTextTags.contains(name) { continue }
                switch name {
                case "h1", "h2", "h3", "h4", "h5", "h6": flush(); kinds.append(.heading)
                case "blockquote": flush(); kinds.append(.quote)
                case "li": flush(); kinds.append(.bullet)
                case "img":
                    if let url = imageURL(attrs, base: base) {
                        flush()
                        out.append(.image(url, alt: collapse(attrs["alt"] ?? "")))
                    }
                default: if blockTags.contains(name) { flush() }
                }
            case .close(let name):
                switch name {
                case "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "li":
                    flush()
                    if kinds.count > 1 { kinds.removeLast() }
                default: if blockTags.contains(name) { flush() }
                }
            }
        }
        flush()
        return out
    }

    /// The first real image (not a 1×1 tracking pixel).
    public static func firstImage(_ html: String, base: URL?) -> URL? {
        for t in tokenize(html) {
            if case .open("img", let attrs) = t, let url = imageURL(attrs, base: base) { return url }
        }
        return nil
    }

    static func imageURL(_ attrs: [String: String], base: URL?) -> URL? {
        if attrs["width"] == "1" || attrs["height"] == "1" || attrs["width"] == "0" || attrs["height"] == "0" { return nil }
        let raw = (attrs["src"] ?? attrs["data-src"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return resolve(raw, base: base)
    }

    /// An http(s) URL, relative ones resolved against `base`; nil for every other scheme.
    public static func resolve(_ raw: String, base: URL?) -> URL? {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.lowercased().hasPrefix("data:") else { return nil }
        let url = URL(string: raw, relativeTo: base)?.absoluteURL ?? URL(string: raw)
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    // MARK: Entities

    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}", "hellip": "…", "mdash": "—",
        "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "sbquo": "‚",
        "bdquo": "„", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢",
        "sect": "§", "deg": "°", "plusmn": "±", "times": "×", "divide": "÷", "middot": "·", "bull": "•", "para": "¶",
        "frac12": "½", "frac14": "¼", "frac34": "¾", "shy": "\u{ad}", "iexcl": "¡", "iquest": "¿", "szlig": "ß",
        "aelig": "æ", "AElig": "Æ", "oslash": "ø", "Oslash": "Ø", "thinsp": "\u{2009}", "ensp": "\u{2002}",
        "emsp": "\u{2003}", "zwnj": "\u{200c}", "zwj": "\u{200d}", "prime": "′", "Prime": "″", "rarr": "→",
        "larr": "←", "uarr": "↑", "darr": "↓", "harr": "↔", "hearts": "♥", "check": "✓", "eth": "ð", "thorn": "þ",
    ]

    private static let accents: [String: Character] = [
        "acute": "\u{301}", "grave": "\u{300}", "circ": "\u{302}", "tilde": "\u{303}", "uml": "\u{308}",
        "ring": "\u{30a}", "cedil": "\u{327}",
    ]

    /// The text an entity name stands for (`eacute` → "é"), nil when unknown.
    static func entity(_ name: String) -> String? {
        if let v = named[name] { return v }
        if name.count > 1, let first = name.first, first.isLetter, let mark = accents[String(name.dropFirst())] {
            return (String(first) + String(mark)).precomposedStringWithCanonicalMapping
        }
        return nil
    }

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            guard ch == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") else {
                out.append(ch)
                i = s.index(after: i)
                continue
            }
            let name = String(s[s.index(after: i)..<semi])
            var replacement: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = entity(name)
            }
            if let replacement {
                out += replacement
                i = s.index(after: semi)
            } else {
                out.append(ch)
                i = s.index(after: i)
            }
        }
        return out
    }
}

/// Finds the feeds a web page advertises (`<link rel="alternate" type="application/rss+xml" href>`).
public enum FeedDiscovery {
    private static let types: Set<String> = ["application/rss+xml", "application/atom+xml", "application/feed+json", "application/rdf+xml"]

    public static func feedLinks(html: String, base: URL) -> [URL] {
        var out: [URL] = []
        for t in HTMLText.tokenize(html) {
            guard case .open(let name, let attrs) = t, name == "link" else { continue }
            let rel = (attrs["rel"] ?? "").lowercased().split(separator: " ")
            guard rel.contains("alternate"), let type = attrs["type"]?.lowercased(), types.contains(type),
                  let href = attrs["href"], let url = HTMLText.resolve(href, base: base) else { continue }
            if !out.contains(url) { out.append(url) }
        }
        return out
    }
}
