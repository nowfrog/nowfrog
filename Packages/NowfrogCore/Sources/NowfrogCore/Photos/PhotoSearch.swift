import Foundation

/// Text rules shared with the Worker (`worker/src/mcp/tools/photos-search.ts`): normalisation and plural variants.
public enum PhotoText {
    /// Lower-cased, accents stripped, split on anything that is not a letter or a digit.
    public static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        for scalar in s.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars {
            let cat = scalar.properties.generalCategory
            if cat == .nonspacingMark || cat == .spacingMark || cat == .enclosingMark { continue }
            if isWordScalar(cat) {
                cur.append(scalar)
            } else if !cur.isEmpty {
                out.append(String(cur))
                cur = String.UnicodeScalarView()
            }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    private static func isWordScalar(_ c: Unicode.GeneralCategory) -> Bool {
        switch c {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    /// Normalised text: tokens joined by one space.
    public static func normalized(_ s: String) -> String { tokens(s).joined(separator: " ") }

    /// The word and its singular candidates (Italian and English plurals), the word first.
    public static func variants(_ w: String) -> [String] {
        var out = [w]
        func add(_ s: String) { if !s.isEmpty && !out.contains(s) { out.append(s) } }
        func stem(_ n: Int) -> String { String(w.dropLast(n)) }
        if w.hasSuffix("chi") { add(stem(3) + "co") }
        if w.hasSuffix("ghi") { add(stem(3) + "go") }
        if w.hasSuffix("che") { add(stem(3) + "ca") }
        if w.hasSuffix("ghe") { add(stem(3) + "ga") }
        if w.hasSuffix("ge") { add(stem(2) + "gia") }
        if w.hasSuffix("ce") { add(stem(2) + "cia") }
        if w.hasSuffix("i") { add(stem(1) + "o"); add(stem(1) + "e"); add(stem(1) + "io") }
        if w.hasSuffix("e") { add(stem(1) + "a") }
        if w.hasSuffix("ies") { add(stem(3) + "y") }
        if w.hasSuffix("es") { add(stem(2)) }
        if w.hasSuffix("s") { add(stem(1)) }
        return out
    }

    static let stopWords: Set<String> = [
        "di", "a", "da", "in", "con", "su", "per", "tra", "fra", "il", "lo", "la", "i", "gli", "le", "l", "un", "uno", "una",
        "e", "ed", "o", "del", "dello", "della", "dei", "degli", "delle", "al", "allo", "alla", "ai", "agli", "alle",
        "nel", "nello", "nella", "nei", "negli", "nelle", "col", "coi", "d", "foto", "photo", "photos", "picture",
        "of", "the", "an", "and", "with", "on", "at",
    ]

    static let months: [String: Int] = [
        "gennaio": 1, "febbraio": 2, "marzo": 3, "aprile": 4, "maggio": 5, "giugno": 6, "luglio": 7, "agosto": 8,
        "settembre": 9, "ottobre": 10, "novembre": 11, "dicembre": 12,
        "january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8,
        "september": 9, "october": 10, "november": 11, "december": 12,
    ]

    /// Colour names (the PC's palette, English) and every form a query may use: plurals, Italian gender and number.
    public static let colorForms: [(color: String, forms: [String])] = [
        ("red", ["red", "reds", "rosso", "rossa", "rossi", "rosse"]),
        ("orange", ["orange", "arancione", "arancioni", "arancio"]),
        ("yellow", ["yellow", "giallo", "gialla", "gialli", "gialle"]),
        ("green", ["green", "greens", "verde", "verdi"]),
        ("turquoise", ["turquoise", "teal", "turchese", "turchesi"]),
        ("light blue", ["light blue", "sky blue", "azzurro", "azzurra", "azzurri", "azzurre", "celeste", "celesti"]),
        ("blue", ["blue", "blues", "blu"]),
        ("purple", ["purple", "violet", "viola"]),
        ("pink", ["pink", "rosa"]),
        ("brown", ["brown", "marrone", "marroni"]),
        ("beige", ["beige"]),
        ("white", ["white", "whites", "bianco", "bianca", "bianchi", "bianche"]),
        ("gray", ["gray", "grey", "grigio", "grigia", "grigi", "grigie"]),
        ("black", ["black", "nero", "nera", "neri", "nere"]),
    ]

    /// Photo flags (set on the PC, English) and the words that ask for them, English and Italian.
    public static let flagTerms: [(flag: String, words: [String])] = [
        ("selfie", ["selfie", "autoscatto"]),
        ("screenshot", ["screenshot", "screen", "schermata"]),
        ("document", ["document", "documento"]),
        ("receipt", ["receipt", "scontrino"]),
        ("portrait", ["portrait", "ritratto"]),
        ("landscape", ["landscape", "paesaggio"]),
        ("night", ["night", "notte", "notturna", "notturno"]),
        ("black and white", ["black and white", "b w", "bianco e nero", "b n", "bn"]),
        ("food", ["food", "cibo"]),
        ("animal", ["animal", "animale"]),
        ("text", ["text", "testo", "scritta"]),
        ("short video", ["short video", "video breve"]),
    ]

    static let seasons: [String: [Int]] = [
        "estate": [6, 7, 8], "summer": [6, 7, 8], "autunno": [9, 10, 11], "autumn": [9, 10, 11], "fall": [9, 10, 11],
        "inverno": [12, 1, 2], "winter": [12, 1, 2], "primavera": [3, 4, 5], "spring": [3, 4, 5],
    ]
}

/// Finds vocabulary concepts in a token sequence (longest span first, plural variants on the span's last token).
public struct PhotoVocabMatcher: Sendable {
    public let entries: [PhotoVocabEntry]
    /// Normalised term → entry index.
    let terms: [String: Int]
    /// Normalised terms of each entry, for textual hits.
    let entryTerms: [[String]]

    public init(entries: [PhotoVocabEntry]) {
        self.entries = entries
        var t: [String: Int] = [:]
        var et: [[String]] = []
        for (i, e) in entries.enumerated() {
            var mine: [String] = []
            for term in e.terms {
                let n = PhotoText.normalized(term)
                if n.isEmpty { continue }
                if !mine.contains(n) { mine.append(n) }
                if t[n] == nil { t[n] = i }
            }
            et.append(mine)
        }
        terms = t
        entryTerms = et
    }

    /// The entry matching tokens[start..<start+len], if any.
    func match(_ tokens: [String], _ start: Int, _ len: Int) -> Int? {
        let head = tokens[start..<(start + len - 1)].joined(separator: " ")
        for v in PhotoText.variants(tokens[start + len - 1]) {
            let key = head.isEmpty ? v : head + " " + v
            if let i = terms[key] { return i }
        }
        return nil
    }
}

/// Every key a query span can match: vocabulary terms, the labels photos carry, colour forms and flag words, each with the
/// (normalised) labels it asks for and the vocabulary entry behind it. Shared rules with the Worker's `termTable`.
/// Labels are English (an entry's `label`); every Italian term of an entry asks for the same English label, so Italian
/// queries ("spiaggia", "auto rossa") find the photos the PC labelled "beach", "red".
public struct PhotoTermTable: Sendable {
    public struct Def: Sendable, Equatable {
        public var labels: [String]
        public var entry: Int?
    }

    let defs: [String: Def]

    public init(vocab: PhotoVocabMatcher, labels: some Sequence<String>) {
        var d: [String: Def] = [:]
        func add(_ key: String, _ label: String) {
            guard !key.isEmpty, !label.isEmpty else { return }
            if d[key] == nil {
                // A colour form or flag word without its own entry takes the entry of the label it stands for.
                d[key] = Def(labels: [], entry: vocab.terms[key] ?? vocab.terms[label])
            }
            if !d[key]!.labels.contains(label) { d[key]!.labels.append(label) }
        }
        for (key, e) in vocab.terms.sorted(by: { $0.key < $1.key }) {
            add(key, PhotoText.normalized(vocab.entries[e].label))
        }
        for l in labels { let n = PhotoText.normalized(l); add(n, n) }
        for (c, forms) in PhotoText.colorForms { for f in forms { add(PhotoText.normalized(f), c) } }
        for (flag, words) in PhotoText.flagTerms { for w in words { add(PhotoText.normalized(w), flag) } }
        defs = d
    }

    func match(_ tokens: [String], _ start: Int, _ len: Int) -> Def? {
        let head = tokens[start..<(start + len - 1)].joined(separator: " ")
        for v in PhotoText.variants(tokens[start + len - 1]) {
            if let d = defs[head.isEmpty ? v : head + " " + v] { return d }
        }
        return nil
    }
}

/// A matched span of the query: the photo labels (normalised) that satisfy it and its vocabulary entry, if any.
public struct PhotoQueryTerm: Sendable, Equatable {
    public var labels: [String]
    public var entry: Int?
    /// The span as typed, normalised.
    public var text: String
}

/// A parsed query: date filters, matched terms (concepts, labels, colours, flags) and the remaining text words.
public struct PhotoQuery: Sendable, Equatable {
    public var years: [Int] = []
    public var months: [Int] = []
    /// Vocabulary entries of the terms, in query order, each once.
    public var concepts: [Int] = []
    public var terms: [PhotoQueryTerm] = []
    public var textWords: [String] = []

    public var isEmpty: Bool { years.isEmpty && months.isEmpty && terms.isEmpty && textWords.isEmpty }

    public static func parse(_ q: String, vocab: PhotoVocabMatcher, labels: [String] = []) -> PhotoQuery {
        parse(q, table: PhotoTermTable(vocab: vocab, labels: labels))
    }

    public static func parse(_ q: String, table: PhotoTermTable) -> PhotoQuery {
        var out = PhotoQuery()
        var rest: [String] = []
        for t in PhotoText.tokens(q) {
            if t.count == 4, let y = Int(t), (1900...2100).contains(y) {
                if !out.years.contains(y) { out.years.append(y) }
            } else if let m = PhotoText.months[t] {
                if !out.months.contains(m) { out.months.append(m) }
            } else if let ms = PhotoText.seasons[t] {
                for m in ms where !out.months.contains(m) { out.months.append(m) }
            } else {
                rest.append(t)
            }
        }
        var i = 0
        while i < rest.count {
            var found: (PhotoTermTable.Def, Int)?
            for len in stride(from: min(4, rest.count - i), through: 1, by: -1) {
                if let d = table.match(rest, i, len) {
                    found = (d, len)
                    break
                }
            }
            if let (d, len) = found {
                let text = rest[i..<(i + len)].joined(separator: " ")
                if !out.terms.contains(where: { $0.entry == d.entry && $0.labels == d.labels }) {
                    out.terms.append(PhotoQueryTerm(labels: d.labels, entry: d.entry, text: text))
                }
                if let e = d.entry, !out.concepts.contains(e) { out.concepts.append(e) }
                i += len
            } else {
                if !PhotoText.stopWords.contains(rest[i]) && !out.textWords.contains(rest[i]) { out.textWords.append(rest[i]) }
                i += 1
            }
        }
        return out
    }
}

/// Filters applied on top of a query, all combinable (AND): the grid's chips, the album/person/favorites views and
/// Claude's tool arguments.
public struct PhotoFilter: Sendable, Equatable, Hashable {
    public var favorites = false
    public var album: String?
    public var person: Int?
    /// "photo" or "video".
    public var kind: String?
    public var year: Int?
    /// Only files without a capture date.
    public var undated = false
    /// Country code, as at the end of the place ("IT").
    public var country: String?
    /// A whole place name ("Taormina, IT").
    public var place: String?
    /// Part of the camera name, any case ("iPhone 15", "Apple iPhone 15 Pro").
    public var camera: String?

    public init(favorites: Bool = false, album: String? = nil, person: Int? = nil, kind: String? = nil, year: Int? = nil,
                undated: Bool = false, country: String? = nil, place: String? = nil, camera: String? = nil) {
        self.favorites = favorites
        self.album = album
        self.person = person
        self.kind = kind
        self.year = year
        self.undated = undated
        self.country = country
        self.place = place
        self.camera = camera
    }

    public var isEmpty: Bool { activeCount == 0 }

    /// How many filters are on (the chips' badge).
    public var activeCount: Int {
        [favorites, album != nil, person != nil, kind != nil, year != nil, undated, country != nil, place != nil, camera != nil]
            .filter { $0 }.count
    }

    /// The filters that depend on the photo alone (type, year, no date, place, camera).
    public func passes(_ p: PhotoEntry) -> Bool {
        if let kind, p.kind != kind { return false }
        if let year, p.year != year { return false }
        if undated, p.taken != nil { return false }
        if let country, p.country?.caseInsensitiveCompare(country) != .orderedSame { return false }
        if let place, p.place?.caseInsensitiveCompare(place) != .orderedSame { return false }
        if let camera {
            let want = PhotoText.normalized(camera)
            if !want.isEmpty {
                guard let cam = p.cam, PhotoText.normalized(cam).contains(want) else { return false }
            }
        }
        return true
    }
}

/// The values the filters can take in an archive, with how many files have each (most first; years newest first).
public struct PhotoFacets: Sendable, Equatable {
    public struct Value<T: Hashable & Sendable>: Sendable, Equatable, Hashable {
        public var value: T
        public var count: Int
    }

    public var years: [Value<Int>] = []
    public var countries: [Value<String>] = []
    public var places: [Value<String>] = []
    public var cameras: [Value<String>] = []
    public var undated = 0
    public var videos = 0

    public init(photos: [PhotoEntry]) {
        var y: [Int: Int] = [:], c: [String: Int] = [:], pl: [String: Int] = [:], cam: [String: Int] = [:]
        for p in photos {
            if let v = p.year { y[v, default: 0] += 1 } else { undated += 1 }
            if p.isVideo { videos += 1 }
            if let v = p.country { c[v, default: 0] += 1 }
            if let v = p.place, !v.isEmpty { pl[v, default: 0] += 1 }
            if let v = p.cam, !v.isEmpty { cam[v, default: 0] += 1 }
        }
        years = y.map { Value(value: $0.key, count: $0.value) }.sorted { $0.value > $1.value }
        func byCount(_ d: [String: Int]) -> [Value<String>] {
            d.map { Value(value: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.value < $1.value }
        }
        countries = byCount(c)
        places = pl.map { Value(value: $0.key, count: $0.value) }.sorted { $0.value < $1.value }
        cameras = byCount(cam)
    }
}

public struct PhotoSearchHit: Sendable, Equatable {
    public var index: Int
    public var score: Float
}

/// The archive ready to search: photos, their image vectors and the vocabulary vectors (all L2-normalised).
///
/// Every query term must hold (AND): the photo carries one of its labels (PC tag, colour, flag) or shows its words in
/// title/caption/OCR/album names (exact hit), or its vocabulary vector scores dot ≥ `conceptMin`. Score = exact hits + dot
/// with the normalised mean of the terms' vectors, so exact hits rank first, then visual similarity. Text words must
/// appear in title, caption, OCR, place, people or album names. Same rules as `worker/src/mcp/tools/photos-search.ts`.
public struct PhotoSearchIndex: Sendable {
    public let photos: [PhotoEntry]
    let vectors: [Float]?
    public let matcher: PhotoVocabMatcher
    public let table: PhotoTermTable
    let vocabVectors: [Float]?
    let dim: Int
    let conceptMin: Float
    /// Normalised title-independent text per photo: OCR text and place.
    let baseText: [String]
    let ocrText: [String]
    /// Normalised labels per photo.
    let labels: [Set<String>]

    public static let defaultConceptMin: Float = 0.20

    public init(photos: [PhotoEntry], vectors: [Float]?, vocab: [PhotoVocabEntry], vocabVectors: [Float]?, dim: Int,
                conceptMin: Float = PhotoSearchIndex.defaultConceptMin) {
        self.photos = photos
        self.vectors = vectors.flatMap { $0.count >= photos.count * dim ? $0 : nil }
        self.matcher = PhotoVocabMatcher(entries: vocab)
        self.vocabVectors = vocabVectors.flatMap { $0.count >= vocab.count * dim ? $0 : nil }
        self.dim = dim
        self.conceptMin = conceptMin
        self.baseText = photos.map { PhotoText.normalized([$0.text ?? "", $0.place ?? ""].joined(separator: " ")) }
        self.ocrText = photos.map { PhotoText.normalized($0.text ?? "") }
        let labels = photos.map { Set($0.labels.map(PhotoText.normalized).filter { !$0.isEmpty }) }
        self.labels = labels
        self.table = PhotoTermTable(vocab: matcher, labels: labels.reduce(into: Set<String>()) { $0.formUnion($1) }.sorted())
    }

    public var hasConceptSearch: Bool { vectors != nil && vocabVectors != nil }

    /// Ranked matches; with an empty query, the photos passing the filter newest first (nothing when the filter is empty too).
    public func search(_ q: String, library: PhotoLibraryState, filter: PhotoFilter = PhotoFilter()) -> [PhotoSearchHit] {
        let query = PhotoQuery.parse(q, table: table)
        if query.isEmpty && filter.isEmpty { return [] }

        let albumPhotos: Set<String>? = filter.album.map { Set(library.album($0)?.photos ?? []) }
        let person = filter.person.map { library.effectiveCluster($0) }
        let favorites = filter.favorites ? Set(library.favorites) : nil
        let termRows: [[Float]?] = query.terms.map { t in t.entry.flatMap { entryRow($0) } }
        let qv = meanVector(termRows.compactMap { $0 })
        let termTexts: [[String]] = query.terms.map { t in
            if let e = t.entry, e < matcher.entryTerms.count { return matcher.entryTerms[e] }
            return [t.text]
        }
        let albumNames = Dictionary(grouping: library.albums.flatMap { a in a.photos.map { ($0, a.name) } }, by: \.0)
            .mapValues { PhotoText.normalized($0.map(\.1).joined(separator: " ")) }
        let wordVariants = query.textWords.map { PhotoText.variants($0) }

        var hits: [PhotoSearchHit] = []
        photoLoop: for (i, p) in photos.enumerated() {
            if !filter.passes(p) { continue }
            if let favorites, !favorites.contains(p.id) { continue }
            if let albumPhotos, !albumPhotos.contains(p.id) { continue }
            if let person, !p.faces.contains(where: { library.effectiveCluster($0.c) == person }) { continue }
            if !query.years.isEmpty { guard let y = p.year, query.years.contains(y) else { continue } }
            if !query.months.isEmpty { guard let m = p.month, query.months.contains(m) else { continue } }

            let meta = library.meta[p.id]
            let own = PhotoText.normalized([meta?.title ?? "", meta?.caption ?? ""].joined(separator: " "))
            let albums = albumNames[p.id] ?? ""
            if !wordVariants.isEmpty {
                let people = PhotoText.normalized(library.names(for: p).joined(separator: " "))
                let hay = [own, baseText[i], people, albums].joined(separator: " | ")
                guard wordVariants.allSatisfy({ vs in vs.contains { hay.contains($0) } }) else { continue }
            }
            if query.terms.isEmpty {
                hits.append(PhotoSearchHit(index: i, score: 0))
                continue
            }
            let hay = [own, ocrText[i], albums].joined(separator: " | ")
            var exact: Float = 0
            for (k, term) in query.terms.enumerated() {
                if term.labels.contains(where: { labels[i].contains($0) }) || termTexts[k].contains(where: { !$0.isEmpty && hay.contains($0) }) {
                    exact += 1
                    continue
                }
                guard let row = termRows[k], let vectors, dot(vectors, i * dim, row) >= conceptMin else { continue photoLoop }
            }
            var score = exact
            if let qv, let vectors { score += dot(vectors, i * dim, qv) }
            hits.append(PhotoSearchHit(index: i, score: score))
        }
        let byScore = !query.terms.isEmpty
        return hits.sorted { a, b in
            if byScore && a.score != b.score { return a.score > b.score }
            let ta = photos[a.index].taken ?? "", tb = photos[b.index].taken ?? ""
            if ta != tb { return ta > tb }
            return photos[a.index].id < photos[b.index].id
        }
    }

    private func entryRow(_ e: Int) -> [Float]? {
        guard let vv = vocabVectors, vectors != nil, e >= 0, (e + 1) * dim <= vv.count else { return nil }
        return Array(vv[(e * dim)..<((e + 1) * dim)])
    }

    private func meanVector(_ rows: [[Float]]) -> [Float]? {
        guard !rows.isEmpty else { return nil }
        var v = [Float](repeating: 0, count: dim)
        for r in rows {
            for k in 0..<dim { v[k] += r[k] }
        }
        let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0 else { return nil }
        return v.map { $0 / norm }
    }

    private func dot(_ m: [Float], _ start: Int, _ q: [Float]) -> Float {
        m.withUnsafeBufferPointer { mb in
            q.withUnsafeBufferPointer { qb in
                var s: Float = 0
                for k in 0..<qb.count { s += mb[start + k] * qb[k] }
                return s
            }
        }
    }
}
