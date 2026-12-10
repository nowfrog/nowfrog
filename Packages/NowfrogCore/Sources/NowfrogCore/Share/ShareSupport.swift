import Foundation

/// The banner after the app took the shared items: "12 items added: 9 SmileAI, 2 Voice Memos, 1 Books".
public struct ShareSummary: Equatable, Sendable {
    public private(set) var counts: [ShareDestination: Int] = [:]
    /// Kept in the inbox for the next try (offline, server down).
    public var waiting = 0
    /// Social Queue items that went to the clipboard (no BufferBuddy channel yet).
    public var copied = 0
    /// Names of items that could not be taken (and were dropped).
    public var failed: [String] = []

    public init() {}

    public mutating func added(_ d: ShareDestination) { counts[d, default: 0] += 1 }

    public var total: Int { counts.values.reduce(0, +) }

    public var isEmpty: Bool { total == 0 && waiting == 0 && copied == 0 && failed.isEmpty }

    public static func + (a: ShareSummary, b: ShareSummary) -> ShareSummary {
        var s = a
        for (d, n) in b.counts { s.counts[d, default: 0] += n }
        s.waiting += b.waiting
        s.copied += b.copied
        s.failed += b.failed
        return s
    }

    public var text: String? {
        var parts: [String] = []
        if total > 0 {
            let order = ShareDestination.allCases
            let list = counts.filter { $0.value > 0 }.sorted {
                $0.value != $1.value ? $0.value > $1.value
                    : (order.firstIndex(of: $0.key) ?? 0) < (order.firstIndex(of: $1.key) ?? 0)
            }.map { "\($0.value) \($0.key.title)" }
            parts.append("\(total) item\(total == 1 ? "" : "s") added: " + list.joined(separator: ", "))
        }
        if copied > 0 { parts.append("\(copied) copied to the clipboard") }
        if waiting > 0 { parts.append("\(waiting) waiting for a connection") }
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A book's title (and author) from its file name. Calibre names files "Title - Author.epub".
public enum ShareBookName {
    public static func parse(_ filename: String) -> (title: String, author: String?) {
        var stem = (filename as NSString).deletingPathExtension
        if stem.hasPrefix(".") { stem = "" }
        stem = stem.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let pieces = stem.components(separatedBy: " - ")
        if pieces.count == 2 {
            let t = pieces[0].trimmingCharacters(in: .whitespaces), a = pieces[1].trimmingCharacters(in: .whitespaces)
            if !t.isEmpty && !a.isEmpty { return (t, a) }
        }
        return (stem.isEmpty ? "Untitled" : stem, nil)
    }
}

/// Which Finance account a bank export belongs to: the only account, or the one whose name is in the file name.
public enum ShareFinanceGuess {
    public static func account(filename: String, accounts: [(id: UUID, name: String)]) -> UUID? {
        if accounts.count == 1 { return accounts[0].id }
        let file = fold(filename)
        var hits: [UUID] = []
        for a in accounts {
            let words = fold(a.name).split(separator: " ").filter { $0.count >= 3 }
            if words.contains(where: { file.contains($0) }) { hits.append(a.id) }
        }
        return hits.count == 1 ? hits[0] : nil
    }

    private static func fold(_ s: String) -> String {
        let lowered = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        return String(lowered.map { $0.isLetter || $0.isNumber ? $0 : " " })
    }
}

/// Turning a shared link into the id a section needs.
public enum ShareLinkResolve {
    /// Letterboxd film pages name their TMDB entry (`data-tmdb-id`, or the TMDB button's link).
    public static func tmdbFromLetterboxd(html: String) -> (id: Int, isTV: Bool)? {
        if let r = html.range(of: #"themoviedb\.org/(movie|tv)/\d+"#, options: .regularExpression) {
            let parts = html[r].split(separator: "/")
            if parts.count >= 3, let id = Int(parts[2]) { return (id, parts[1] == "tv") }
        }
        if let r = html.range(of: #"data-tmdb-id="\d+""#, options: .regularExpression) {
            let digits = html[r].filter { $0.isASCII && $0.isNumber }
            let isTV = html.range(of: #"data-tmdb-type="tv""#, options: .regularExpression) != nil
            if let id = Int(digits) { return (id, isTV) }
        }
        return nil
    }

    /// TVMaze finds a show by its IMDb id.
    public static func tvmazeLookup(imdb: String) -> URL? {
        guard imdb.range(of: #"^tt\d+$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://api.tvmaze.com/lookup/shows?imdb=\(imdb)")
    }

    public static func tvmazeId(json: Data) -> Int? {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        return (obj["id"] as? Int) ?? (obj["id"] as? NSNumber)?.intValue
    }
}

/// The App Group the app and its share extension share. SideStore re-signs with a free Apple ID and renames the
/// group to `<group>.<TEAMID>`, recording the real names under `ALTAppGroups` in each bundle's Info.plist.
public enum ShareAppGroup {
    public static let configured = "group.com.nowfrog.app"

    /// The names to try, best first: SideStore's renamed group, then the one in the entitlements.
    public static func candidates(configured: String = configured, sideloaded: [String]?) -> [String] {
        let renamed = (sideloaded ?? []).filter { $0.hasPrefix(configured + ".") }.sorted { $0.count < $1.count }
        var out = renamed
        if !out.contains(configured) { out.append(configured) }
        return out
    }
}
