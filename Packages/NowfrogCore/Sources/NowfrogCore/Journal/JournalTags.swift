import Foundation

/// `#words` in an entry's title or text. They stay in the text as written and also count as the entry's tags.
public enum JournalHashtags {
    public struct Segment: Equatable, Sendable {
        /// The characters as written (`#beach` for a tag).
        public let text: String
        /// The tag without its `#`, when this segment is one.
        public let tag: String?
    }

    /// Every hashtag once, in order of appearance (case-insensitive; the first spelling wins).
    /// A tag is `#` followed by letters, digits, `_` or `-`, with at least one letter, and not glued to a word,
    /// a `#`, `&` or `/` before it (so `a#b`, `page#frag`, `##`, `&#38;` and `#1` are not tags).
    public static func extract(_ s: String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for case let tag? in segments(s).map(\.tag) where seen.insert(JournalQuery.fold(tag)).inserted {
            out.append(tag)
        }
        return out
    }

    /// `tags` followed by the hashtags of `text` that are not among them yet.
    public static func merge(_ tags: [String], from text: String) -> [String] {
        var seen = Set(tags.map(JournalQuery.fold))
        var out = tags
        for t in extract(text) where seen.insert(JournalQuery.fold(t)).inserted { out.append(t) }
        return out
    }

    /// `s` cut into plain runs and hashtags; joining the texts gives `s` back.
    public static func segments(_ s: String) -> [Segment] {
        let chars = Array(s)
        var out: [Segment] = []
        var plain = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "#", i == 0 || isBoundary(chars[i - 1]) {
                var j = i + 1
                while j < chars.count, isTagCharacter(chars[j]) { j += 1 }
                // Trailing dashes are punctuation ("#sun-").
                while j > i + 1, chars[j - 1] == "-" { j -= 1 }
                let body = String(chars[(i + 1)..<j])
                if body.contains(where: { $0.isLetter }) {
                    if !plain.isEmpty { out.append(Segment(text: plain, tag: nil)); plain = "" }
                    out.append(Segment(text: "#" + body, tag: body))
                    i = j
                    continue
                }
            }
            plain.append(chars[i])
            i += 1
        }
        if !plain.isEmpty { out.append(Segment(text: plain, tag: nil)) }
        return out
    }

    private static func isTagCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "-"
    }

    private static func isBoundary(_ c: Character) -> Bool {
        !(c.isLetter || c.isNumber || c == "_" || c == "#" || c == "&" || c == "/")
    }
}

public extension JournalEntry {
    /// The stored tags plus the hashtags written in the title and text (older files may not list them yet).
    var allTags: [String] {
        JournalHashtags.merge(tags, from: title + "\n" + text)
    }
}

/// One line of the Tags page.
public struct JournalTagCount: Equatable, Hashable, Sendable, Identifiable {
    public let name: String
    public let count: Int
    public var id: String { JournalQuery.fold(name) }

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

public extension JournalQuery {
    /// Every tag in use with the number of entries carrying it, alphabetically. Hashtags in the text count.
    static func tagCounts(_ entries: [JournalEntry]) -> [JournalTagCount] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for e in entries {
            for t in e.allTags {
                let key = fold(t)
                if names[key] == nil { names[key] = t }
                counts[key, default: 0] += 1
            }
        }
        return names.map { JournalTagCount(name: $0.value, count: counts[$0.key] ?? 0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// The few Markdown shapes an entry's text is shown with: paragraphs, bulleted, numbered and check lists.
/// Anything else (quotes, indented code, tables) is shown as the plain text it is: never in a box.
public enum JournalBlock: Equatable, Hashable, Sendable {
    case paragraph(String)
    /// One or more empty lines.
    case blank
    case bullet(level: Int, String)
    case numbered(level: Int, number: String, String)
    case check(level: Int, checked: Bool, String)
}

public enum JournalMarkdown {
    public static func blocks(_ text: String) -> [JournalBlock] {
        var out: [JournalBlock] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let spaces = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
            let line = raw.trimmingCharacters(in: .whitespaces)
            let level = min(spaces / 2, 6)
            if line.isEmpty {
                if let last = out.last, last != .blank { out.append(.blank) }
                continue
            }
            if let item = listItem(line, level: level) {
                out.append(item)
            } else if case .paragraph(let p)? = out.last {
                out[out.count - 1] = .paragraph(p + "\n" + line)
            } else {
                out.append(.paragraph(line))
            }
        }
        if out.last == .blank { out.removeLast() }
        return out
    }

    private static func listItem(_ line: String, level: Int) -> JournalBlock? {
        for marker in ["- ", "* ", "+ ", "• "] where line.hasPrefix(marker) {
            let rest = String(line.dropFirst(marker.count))
            let lower = rest.lowercased()
            if lower.hasPrefix("[ ] ") || lower == "[ ]" {
                return .check(level: level, checked: false, String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces))
            }
            if lower.hasPrefix("[x] ") || lower == "[x]" {
                return .check(level: level, checked: true, String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces))
            }
            return .bullet(level: level, rest.trimmingCharacters(in: .whitespaces))
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        if (1...3).contains(digits.count) {
            let after = line.dropFirst(digits.count)
            if let p = after.first, p == "." || p == ")", after.dropFirst().first == " " {
                return .numbered(level: level, number: digits + String(p),
                                 String(after.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
}
