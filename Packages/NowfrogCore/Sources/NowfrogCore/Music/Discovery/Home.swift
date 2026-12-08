import Foundation

/// SF home.ts: texts and presentation choices of the "For You" Home (mixes, Weekly, New Releases) and of the mix page.
/// Pure logic; texts in the translator's language.
public enum Home {
    /// Date above "For You": "lunedì 16 novembre", "Monday, November 16" (local time of `timeZone`).
    public static func formatDate(_ d: Date, _ tr: SFTranslator, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: tr.locale)
        f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return f.string(from: d)
    }

    private static func kindKey(_ k: ReleaseKind) -> String {
        switch k {
        case .album: return "home.release.album"
        case .single: return "home.release.single"
        case .ep: return "home.release.ep"
        }
    }

    private static func reasonKey(_ r: NewReleaseReason) -> String {
        r == .followed ? "home.release.followed" : "home.release.listened"
    }

    /// Subtitle of a New Release, like Apple Music: "Singolo · Calcutta, Coez", "EP · Gazzelle"; albums only the
    /// artists. Without artists the kind stays ("Singolo", "EP", "Album"; no kind counts as Album).
    public static func releaseSubtitle(kind: ReleaseKind?, artists: [String], _ tr: SFTranslator) -> String {
        let kind = kind ?? .album
        let names = joinParts(artists, ", ")
        if names.isEmpty { return tr.t(kindKey(kind)) }
        return kind == .album ? names : joinParts([tr.t(kindKey(kind)), names])
    }

    /// VoiceOver label of a New Release: title, subtitle and reason ("Artista che segui"/"che ascolti").
    public static func releaseAccessibilityLabel(title: String, kind: ReleaseKind?, artists: [String], reason: NewReleaseReason,
                                                 _ tr: SFTranslator) -> String {
        joinParts([title, releaseSubtitle(kind: kind, artists: artists, tr), tr.t(reasonKey(reason))], ", ")
    }

    public static func releaseSubtitle(_ r: NewRelease, _ tr: SFTranslator) -> String { releaseSubtitle(kind: r.kind, artists: r.artists, tr) }
    public static func releaseAccessibilityLabel(_ r: NewRelease, _ tr: SFTranslator) -> String {
        releaseAccessibilityLabel(title: r.title, kind: r.kind, artists: r.artists, reason: r.reason, tr)
    }

    /// Line of the mix page: the Weekly is renewed on Monday, the Mixes every day.
    public static func mixFreshness(_ id: String, _ tr: SFTranslator) -> String {
        id == Weekly.id ? tr.t("home.weekly.updated") : tr.t("home.mix.updated")
    }

    /// `^daily:(\d+)$` → the digits.
    private static func dailyNumber(_ id: String) -> String? {
        let prefix = "\(DailyMixes.prefix):"
        guard id.hasPrefix(prefix) else { return nil }
        let digits = id.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.unicodeScalars.allSatisfy({ (0x30...0x39).contains($0.value) }) else { return nil }
        return String(digits)
    }

    /// Subtitle of the Mixes saved before the Languages phase: "A, B, C e altri".
    static let legacyMoreSuffix = " e altri"

    /// Subtitle of a Daily Mix from the saved value: names followed by moreSuffix (or the old " e altri") become
    /// "A, B e altri" / "A, B and more" in the active language; otherwise the string stays as it is.
    public static func dailyMixSubtitle(_ stored: String, _ tr: SFTranslator) -> String {
        guard let suffix = [DailyMixes.moreSuffix, legacyMoreSuffix].first(where: { stored.hasSuffix($0) }) else { return stored }
        let names = String(stored.dropLast(suffix.count))
        return names.isEmpty ? stored : tr.t("home.mix.namesAndMore", ["names": .string(names)])
    }

    /// Title of a generated playlist in the active language, instead of the saved one: Weekly, "Mix N"; other ids keep
    /// the saved title.
    public static func generatedTitle(id: String, title: String, _ tr: SFTranslator) -> String {
        if id == Weekly.id { return tr.t("home.weekly.title") }
        if let n = dailyNumber(id) { return tr.t("home.mix.title", ["n": .number(Double(n) ?? 0)]) }
        return title
    }

    /// Play context of a mix: the title is in the active language ("Playing from…" reads it from here).
    public static func mixPlayContext(id: String, title: String, _ tr: SFTranslator) -> PlayContext {
        PlayContext(type: .mix, id: id, title: generatedTitle(id: id, title: title, tr))
    }

    /// Subtitle of a generated playlist in the active language: the Weekly from its number of tracks, the Mixes from
    /// the saved names (dailyMixSubtitle); other ids keep the saved subtitle.
    public static func generatedSubtitle(id: String, subtitle: String, trackCount: Int, _ tr: SFTranslator) -> String {
        if id == Weekly.id { return Weekly.subtitle(trackCount, tr) }
        return dailyNumber(id) != nil ? dailyMixSubtitle(subtitle, tr) : subtitle
    }

    public static func generatedTitle(_ p: GeneratedPlaylist, _ tr: SFTranslator) -> String { generatedTitle(id: p.id, title: p.title, tr) }
    public static func generatedSubtitle(_ p: GeneratedPlaylist, _ tr: SFTranslator) -> String {
        generatedSubtitle(id: p.id, subtitle: p.subtitle, trackCount: p.tracks.count, tr)
    }
    public static func mixPlayContext(_ p: GeneratedPlaylist, _ tr: SFTranslator) -> PlayContext { mixPlayContext(id: p.id, title: p.title, tr) }

    /// Color (index in a palette of `count` colors) of a generated playlist, always the same for the same id: "Mix N"
    /// takes color N, the Weekly the last; other ids a color from their hash.
    public static func mixPaletteIndex(_ id: String, _ count: Int) -> Int {
        if count <= 0 { return 0 }
        if id == Weekly.id { return count - 1 }
        if let digits = dailyNumber(id), let n = Double(digits), n >= 1 {
            return Int((n - 1).truncatingRemainder(dividingBy: Double(count)))
        }
        var h: UInt32 = 0
        for unit in id.utf16 { h = h &* 31 &+ UInt32(unit) }
        return Int(h % UInt32(count))
    }

    /// Mosaic of square covers filling a wide tile: side of each cover, columns and rows.
    public struct MosaicLayout: Equatable, Sendable {
        public var side: Double
        public var columns: Int
        public var rows: Int
        public init(side: Double, columns: Int, rows: Int) { self.side = side; self.columns = columns; self.rows = rows }
    }

    /// Mosaic for the Weekly card (wide and low): two rows of covers if there are enough, otherwise one row as tall as
    /// the card; with too few no mosaic (just the color). The columns reach the right edge: the last may overflow a
    /// little and the tile clips it. Never repeated covers.
    public static func mosaicLayout(available: Int, width: Double, height: Double) -> MosaicLayout? {
        if !(width > 0) || !(height > 0) { return nil }
        for rows in [2, 1] {
            let side = height / Double(rows)
            let c = (width / side).rounded(.up)
            guard c.isFinite, c <= 1e9 else { return nil }
            let columns = Int(c)
            if columns * rows <= available { return MosaicLayout(side: side, columns: columns, rows: rows) }
        }
        return nil
    }

    /// First `max` distinct covers of the tracks (2×2 mosaic of the mix tile).
    public static func distinctArtworks(_ tracks: [Track], max: Int = 4) -> [String] {
        var out: [String] = []
        for track in tracks {
            if out.count >= max { break }
            if let url = track.artworkUrl, !url.isEmpty, !out.contains(url) { out.append(url) }
        }
        return out
    }
}
