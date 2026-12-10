import Foundation

/// Name matching for Siri, Shortcuts and Spotlight: what a spoken or typed name ("the office", "Amelie") finds among
/// books, films, shows, playlists, counters, channels and accounts. Case, accents and punctuation never matter; a
/// leading article is optional unless the query says it.
public enum AssistantMatch {
    /// Lowercased, accents removed, punctuation turned into single spaces.
    public static func fold(_ s: String) -> String {
        let plain = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var out = ""
        var space = false
        for ch in plain {
            if ch.isLetter || ch.isNumber {
                if space, !out.isEmpty { out.append(" ") }
                out.append(ch)
                space = false
            } else {
                space = true
            }
        }
        return out
    }

    private static let articles: Set<String> = ["the", "a", "an", "il", "lo", "la", "i", "gli", "le", "l"]
    private static let stopwords: Set<String> = articles.union(["of", "and", "di", "e"])

    private static func dropArticle(_ folded: String) -> String {
        let words = folded.split(separator: " ")
        guard words.count > 1, articles.contains(String(words[0])) else { return folded }
        return words.dropFirst().joined(separator: " ")
    }

    /// 5 same name, 4 starts with the query's words, 3 starts with it, 2 has all its words, 1 contains it, 0 no match.
    public static func score(_ query: String, _ name: String) -> Int {
        let q = fold(query)
        guard !q.isEmpty else { return 0 }
        let n = fold(name)
        let queryHasArticle = dropArticle(q) != q
        let bare = queryHasArticle ? n : dropArticle(n)
        if n == q || bare == q { return 5 }
        if n.hasPrefix(q + " ") || bare.hasPrefix(q + " ") { return 4 }
        if n.hasPrefix(q) || bare.hasPrefix(q) { return 3 }
        let nameWords = Set(n.split(separator: " ").map(String.init))
        let wanted = q.split(separator: " ").map(String.init).filter { !stopwords.contains($0) }
        if !wanted.isEmpty, wanted.allSatisfy(nameWords.contains) { return 2 }
        if n.contains(q) { return 1 }
        return 0
    }

    /// The matches, best first (shorter names first among equals, then the given order).
    public static func rank<T>(_ query: String, _ items: [T], name: (T) -> String) -> [T] {
        items.enumerated()
            .compactMap { i, item -> (T, Int, Int, Int)? in
                let s = score(query, name(item))
                return s > 0 ? (item, s, name(item).count, i) : nil
            }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                if a.2 != b.2 { return a.2 < b.2 }
                return a.3 < b.3
            }
            .map(\.0)
    }

    /// The single best match, or nil when nothing matches or two items tie for the top.
    public static func best<T>(_ query: String, _ items: [T], name: (T) -> String) -> T? {
        let scored = items.map { ($0, score(query, name($0))) }.filter { $0.1 > 0 }
        guard let top = scored.map(\.1).max() else { return nil }
        let winners = scored.filter { $0.1 == top }
        return winners.count == 1 ? winners[0].0 : nil
    }
}
