import Foundation

/// SF blend.ts: the key of a track (same song in different versions), "Suggest less" artist keys and the blend of
/// the candidate pools.
public enum Blend {
    // MARK: track key

    /// Words that, after a dash, mark a version of the same song ("- Live at…", "- 2015 Remaster").
    private static let versionWords: Set<String> = [
        "live", "remaster", "remastered", "remasterizzato", "remasterizzata", "version", "versione", "edit", "mix", "remix",
        "acoustic", "acustico", "acustica", "unplugged", "official", "video", "audio", "lyric", "lyrics", "testo", "feat", "ft",
        "featuring", "mono", "stereo", "demo", "instrumental", "strumentale", "radio",
    ]

    /// SF `PUNCTUATION` (ASCII and typographic punctuation, and whitespace): becomes one space.
    private static func isPunctuation(_ s: Unicode.Scalar) -> Bool {
        if s.isJSWhitespace { return true }
        switch s.value {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E, 0xA0, 0xB4, 0x2018, 0x2019, 0x201C, 0x201D, 0x2013, 0x2014, 0x2026:
            return true
        default:
            return false
        }
    }

    /// NFD without the combining marks U+0300–U+036F.
    static func stripAccents(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(u.value) { out.append(u) }
        return String(out)
    }

    /// Lowercase, no accents, punctuation reduced to single spaces, trimmed.
    static func clean(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for u in stripAccents(s.lowercased()).unicodeScalars {
            if isPunctuation(u) { pendingSpace = true; continue }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.append(u)
        }
        if pendingSpace { out.append(" ") }
        return String(out).jsTrimmed()
    }

    /// `s.replace(/\([^)]*\)|\[[^\]]*\]/g, ' ')`.
    private static func dropBrackets(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out: [Unicode.Scalar] = []
        var i = 0
        while i < s.count {
            let open = s[i]
            if open == "(" || open == "[" {
                let close: Unicode.Scalar = open == "(" ? ")" : "]"
                if let j = s[(i + 1)...].firstIndex(of: close) {
                    out.append(" ")
                    i = j + 1
                    continue
                }
            }
            out.append(open)
            i += 1
        }
        return out
    }

    /// `s.replace(/\s(feat\.?|ft\.|featuring)\s.*$/, '')`.
    private static func dropFeat(_ s: [Unicode.Scalar]) -> [Unicode.Scalar] {
        func matches(_ i: Int, _ word: String) -> Int? {
            let w = Array(word.unicodeScalars)
            guard i + w.count <= s.count, Array(s[i..<(i + w.count)]) == w else { return nil }
            return i + w.count
        }
        for i in s.indices where s[i].isJSWhitespace {
            for word in ["feat.", "feat", "ft.", "featuring"] {
                guard let end = matches(i + 1, word), end < s.count, s[end].isJSWhitespace else { continue }
                if !s[(end + 1)...].contains(where: \.isJSLineTerminator) { return Array(s[..<i]) }
            }
        }
        return s
    }

    /// `s.split(/\s[-–—]\s/)`.
    private static func splitDashes(_ s: [Unicode.Scalar]) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        var i = 0
        while i < s.count {
            if i + 2 < s.count, s[i].isJSWhitespace, ["-", "\u{2013}", "\u{2014}"].contains(s[i + 1]), s[i + 2].isJSWhitespace {
                parts.append(String(current))
                current = String.UnicodeScalarView()
                i += 3
                continue
            }
            current.append(s[i])
            i += 1
        }
        parts.append(String(current))
        return parts
    }

    /// `VERSION_WORDS.test(part)`: a whole ASCII word (JavaScript `\b`) among the version words.
    private static func hasVersionWord(_ part: String) -> Bool {
        var word = ""
        for u in part.unicodeScalars {
            let v = u.value
            if (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) || v == 0x5F {
                word.unicodeScalars.append(u)
            } else {
                if versionWords.contains(word) { return true }
                word = ""
            }
        }
        return versionWords.contains(word)
    }

    /// Title without brackets, "feat.", the "<artist> - " prefix and version dashes. `artist` already cleaned.
    private static func baseTitle(_ title: String, _ artist: String) -> String {
        let s = dropFeat(dropBrackets(Array(title.lowercased().unicodeScalars)))
        var parts = splitDashes(s)
        // "Vasco Rossi - Albachiara (Official Video)": the first piece is the first artist.
        if parts.count > 1 && !artist.isEmpty && clean(parts[0]) == artist { parts.removeFirst() }
        var kept: [String] = []
        for part in parts {
            if !kept.isEmpty && hasVersionWord(stripAccents(part)) { break }
            kept.append(part)
        }
        let base = clean(kept.joined(separator: " - "))
        return base.isEmpty ? clean(title) : base
    }

    /// First artist cleaned ("" without artists). Independent of artistId: the same artist with and without id has
    /// the same key.
    public static func firstArtist(_ t: Track) -> String { clean(t.artists.first ?? "") }

    /// Key of the same song in different versions (remaster, live, official video, "feat."): base title + first
    /// artist, lowercase and without accents.
    public static func trackKey(_ t: Track) -> String {
        let artist = firstArtist(t)
        return "\(baseTitle(t.title, artist))|\(artist)"
    }

    /// Artist keys of a track as those of "Suggest less" (artist_id, or the first artist lowercased). Empty keys never
    /// exclude.
    public static func artistKeysOf(_ t: Track) -> [String] {
        var keys: [String] = []
        if let id = t.artistId, !id.isEmpty { keys.append(id) }
        let name = (t.artists.first ?? "").lowercased()
        if !name.isEmpty { keys.append(name) }
        return keys
    }

    /// Artists with at least this many "Suggest less" are excluded altogether.
    public static let dislikesToExcludeArtist = 2

    /// Artist keys with at least 2 "Suggest less" (empty keys do not count). Each one counts for its key and for the
    /// first artist's name, so the same artist with and without id is excluded.
    public static func dislikedArtistKeys(_ dislikes: [Dislike]) -> Set<String> {
        var perArtist: [String: Int] = [:]
        for d in dislikes {
            for key in Set([d.artistKey, d.artistName ?? ""]) where !key.isEmpty {
                perArtist[key, default: 0] += 1
            }
        }
        return Set(perArtist.filter { $0.value >= dislikesToExcludeArtist }.keys)
    }

    // MARK: blend

    enum PoolName: Int, CaseIterable { case radio = 0, similar, far }

    /// At most this many tracks in a row by the same first artist.
    static let maxSameArtistRun = 2

    public struct Options: Sendable {
        public var count: Int
        public var familiarity: Double
        /// Ids to exclude (Suggest less, already queued, already heard).
        public var exclude: Set<String>
        /// trackKeys to exclude (already queued).
        public var excludeKeys: Set<String>
        /// Artist keys to exclude (see artistKeysOf).
        public var excludeArtists: Set<String>
        public var random: DiscoveryRandom
        /// Tracks before the batch, in play order: they count for the same-artist limit (the last 2 are enough).
        public var history: [Track]
        public init(count: Int, familiarity: Double, exclude: Set<String> = [], excludeKeys: Set<String> = [],
                    excludeArtists: Set<String> = [], random: @escaping DiscoveryRandom, history: [Track] = []) {
            self.count = count; self.familiarity = familiarity; self.exclude = exclude; self.excludeKeys = excludeKeys
            self.excludeArtists = excludeArtists; self.random = random; self.history = history
        }
    }

    /// JavaScript `Math.round` for the quotas.
    private static func jsRound(_ x: Double) -> Int {
        let r = (x + 0.5).rounded(.down)
        return r.isFinite ? Int(max(min(r, 1e15), -1e15)) : 0
    }

    /// Quotas per pool: rounded, they add up to `count`.
    private static func quotas(_ count: Int, _ familiarity: Double) -> [PoolName: Int] {
        let w = Familiarity.poolWeights(familiarity)
        let radio = min(count, jsRound(Double(count) * w.radio))
        let similar = min(count - radio, jsRound(Double(count) * w.similar))
        return [.radio: radio, .similar: similar, .far: count - radio - similar]
    }

    /// Picks up to `count` tracks from the pools by the slider's quotas, in mixed order. Dedups by id and trackKey,
    /// drops the excluded and never puts more than 2 tracks in a row by the same first artist (if nothing else is
    /// left, it stops). When a pool runs out the next one is used: radio → similar → far → radio.
    public static func blendCandidates(_ pools: Pools, _ opts: Options) -> [Track] {
        let count = max(0, opts.count)
        let q = quotas(count, opts.familiarity)
        let slots = shuffled(PoolName.allCases.flatMap { name in Array(repeating: name, count: max(0, q[name] ?? 0)) }, opts.random)
        var remaining: [PoolName: [Track]] = [.radio: pools.radio, .similar: pools.similar, .far: pools.far]
        var seenIds = Set<String>()
        var seenKeys = Set<String>()
        var out: [Track] = []

        func unusable(_ t: Track, _ key: String) -> Bool {
            opts.exclude.contains(t.id) || seenIds.contains(t.id) || opts.excludeKeys.contains(key) || seenKeys.contains(key)
                || artistKeysOf(t).contains(where: { opts.excludeArtists.contains($0) })
        }

        func wouldRepeatArtist(_ t: Track) -> Bool {
            let artist = firstArtist(t)
            let last = (opts.history + out).suffix(maxSameArtistRun)
            if artist.isEmpty || last.count < maxSameArtistRun { return false }
            return last.allSatisfy { firstArtist($0) == artist }
        }

        /// First usable track of the pool; unusable ones are dropped, those of the repeated artist stay.
        func take(_ name: PoolName) -> Track? {
            var list = remaining[name] ?? []
            defer { remaining[name] = list }
            var i = 0
            while i < list.count {
                let t = list[i]
                let key = trackKey(t)
                if unusable(t, key) { list.remove(at: i); continue }
                if wouldRepeatArtist(t) { i += 1; continue }
                list.remove(at: i)
                seenIds.insert(t.id)
                seenKeys.insert(key)
                return t
            }
            return nil
        }

        let cycle = PoolName.allCases
        for slot in slots {
            var pick: Track?
            var k = 0
            while k < cycle.count && pick == nil {
                pick = take(cycle[(slot.rawValue + k) % cycle.count])
                k += 1
            }
            guard let pick else { break } // no pool has usable tracks left
            out.append(pick)
        }
        return out
    }
}
