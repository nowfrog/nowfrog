import Foundation

/// One face in a photo: its cluster and its box (x, y, w, h as fractions of the image).
public struct PhotoFace: Codable, Sendable, Hashable {
    public var c: Int
    public var b: [Double]

    public init(c: Int, b: [Double]) {
        self.c = c
        self.b = b
    }
}

/// A concept tag the PC gave a photo: English label and score 0…1 (best first in `PhotoEntry.tags`).
public struct PhotoTag: Codable, Sendable, Hashable {
    public var t: String
    public var s: Double

    public init(t: String, s: Double) {
        self.t = t
        self.s = s
    }

    /// `{"t": "barca", "s": 0.31}`, also a bare `"barca"` (score 1) or a missing score.
    public init(from decoder: Decoder) throws {
        if let bare = try? decoder.singleValueContainer().decode(String.self) {
            t = bare
            s = 1
        } else {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            t = try c.decode(String.self, forKey: .t)
            s = (try? c.decodeIfPresent(Double.self, forKey: .s)).flatMap { $0 } ?? 1
        }
        if t.isEmpty { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "empty tag")) }
    }

    private enum CodingKeys: String, CodingKey { case t, s }
}

/// Decodes an array element by element, dropping the elements that fail.
struct LossyArray<Element: Decodable>: Decodable {
    var elements: [Element] = []

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let e = try? c.decode(Element.self) {
                elements.append(e)
            } else {
                _ = try? c.decode(Skip.self)
            }
        }
    }

    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}  // always succeeds, so the container moves on
    }
}

/// One photo or video of the archive, as the PC pipeline publishes it (`tools/photos/nfphotos/export.py`).
/// `id` is the content hash: the key of everything Andrea adds in the app (favorites, albums, titles).
public struct PhotoEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Relative to the library root, forward slashes: `2019/2019-08-14_183205.jpg` or `Senza data/IMG_1.png`.
    public var path: String
    /// Local capture time `YYYY-MM-DDTHH:MM:SS` (no zone), nil when the file has no date.
    public var taken: String?
    public var kind: String
    public var w: Int?
    public var h: Int?
    public var pack: String?
    public var off: Int
    public var len: Int
    public var place: String?
    public var gps: [Double]?
    public var text: String?
    public var faces: [PhotoFace]
    /// Camera device "<Make> <Model>" (EXIF / QuickTime), nil when the file does not say.
    public var cam: String?
    public var lens: String?
    /// PC labels (`tools/photos/nfphotos/labels.py`), all English: concept tags best first, dominant colours (most first)
    /// and flags ("selfie", "screenshot", "document", "receipt", "portrait", "landscape", "night", "black and white", "food",
    /// "animal", "text", "short video"). Empty when the manifest has none.
    public var tags: [PhotoTag]
    public var colors: [String]
    public var flags: [String]
    /// What the PC script applied from the photo's edit file (`PhotoEdit`): nil when the photo was never edited.
    public var edit: PhotoManifestEdit?
    /// A video's length in seconds (nil for photos and for manifests made before the PC published it).
    public var dur: Double?

    public init(id: String, path: String, taken: String?, kind: String, w: Int? = nil, h: Int? = nil, pack: String? = nil,
                off: Int = 0, len: Int = 0, place: String? = nil, gps: [Double]? = nil, text: String? = nil, faces: [PhotoFace] = [],
                cam: String? = nil, lens: String? = nil, tags: [PhotoTag] = [], colors: [String] = [], flags: [String] = [],
                edit: PhotoManifestEdit? = nil) {
        self.id = id
        self.path = path
        self.taken = taken
        self.kind = kind
        self.w = w
        self.h = h
        self.pack = pack
        self.off = off
        self.len = len
        self.place = place
        self.gps = gps
        self.text = text
        self.faces = faces
        self.cam = cam
        self.lens = lens
        self.tags = tags
        self.colors = colors
        self.flags = flags
        self.edit = edit
    }

    enum CodingKeys: String, CodingKey {
        case id, path, taken, kind, w, h, pack, off, len, place, gps, text, faces, cam, lens, tags, colors, flags, edit, dur
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        taken = try c.decodeIfPresent(String.self, forKey: .taken)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "photo"
        w = try c.decodeIfPresent(Int.self, forKey: .w)
        h = try c.decodeIfPresent(Int.self, forKey: .h)
        pack = try c.decodeIfPresent(String.self, forKey: .pack)
        off = try c.decodeIfPresent(Int.self, forKey: .off) ?? 0
        len = try c.decodeIfPresent(Int.self, forKey: .len) ?? 0
        place = try c.decodeIfPresent(String.self, forKey: .place)
        gps = try c.decodeIfPresent([Double].self, forKey: .gps)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        faces = try c.decodeIfPresent([PhotoFace].self, forKey: .faces) ?? []
        cam = (try? c.decodeIfPresent(String.self, forKey: .cam)).flatMap { $0 }
        lens = (try? c.decodeIfPresent(String.self, forKey: .lens)).flatMap { $0 }
        tags = (((try? c.decodeIfPresent(LossyArray<PhotoTag>.self, forKey: .tags)) ?? nil)?.elements ?? [])
            .sorted { $0.s > $1.s }
        colors = ((try? c.decodeIfPresent([String].self, forKey: .colors)) ?? nil) ?? []
        flags = ((try? c.decodeIfPresent([String].self, forKey: .flags)) ?? nil) ?? []
        edit = (try? c.decodeIfPresent(PhotoManifestEdit.self, forKey: .edit)) ?? nil
        dur = (try? c.decodeIfPresent(Double.self, forKey: .dur)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(path, forKey: .path)
        try c.encodeIfPresent(taken, forKey: .taken)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(w, forKey: .w)
        try c.encodeIfPresent(h, forKey: .h)
        try c.encodeIfPresent(pack, forKey: .pack)
        try c.encode(off, forKey: .off)
        try c.encode(len, forKey: .len)
        try c.encodeIfPresent(place, forKey: .place)
        try c.encodeIfPresent(gps, forKey: .gps)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encode(faces, forKey: .faces)
        try c.encodeIfPresent(cam, forKey: .cam)
        try c.encodeIfPresent(lens, forKey: .lens)
        if !tags.isEmpty { try c.encode(tags, forKey: .tags) }
        if !colors.isEmpty { try c.encode(colors, forKey: .colors) }
        if !flags.isEmpty { try c.encode(flags, forKey: .flags) }
        try c.encodeIfPresent(edit, forKey: .edit)
        try c.encodeIfPresent(dur, forKey: .dur)
    }

    /// Every label the photo carries: tag names, colours, flags.
    public var labels: [String] { tags.map(\.t) + colors + flags }

    /// Does the photo carry this label (tag, colour or flag)? Compared normalised (case and accents ignored).
    public func carries(_ label: String) -> Bool {
        let want = PhotoText.normalized(label)
        return !want.isEmpty && labels.contains { PhotoText.normalized($0) == want }
    }

    public var isVideo: Bool { kind == "video" }
    /// "Taormina, IT" → "Taormina" / "IT" (the PC names places "<town>, <country code>").
    public var city: String? {
        guard let place, !place.isEmpty else { return nil }
        guard let r = place.range(of: ", ", options: .backwards) else { return place }
        return String(place[..<r.lowerBound])
    }
    public var country: String? {
        guard let place, let r = place.range(of: ", ", options: .backwards) else { return nil }
        let cc = place[r.upperBound...]
        return cc.isEmpty ? nil : String(cc)
    }
    public var hasThumbnail: Bool { pack != nil && len > 0 }
    public var fileName: String { path.split(separator: "/").last.map(String.init) ?? path }
    /// Width / height, 1 when unknown.
    public var aspect: Double {
        guard let w, let h, w > 0, h > 0 else { return 1 }
        return Double(w) / Double(h)
    }

    public var year: Int? { taken.flatMap { Int($0.prefix(4)) } }
    public var month: Int? {
        guard let t = taken, t.count >= 7 else { return nil }
        return Int(t.dropFirst(5).prefix(2))
    }

    /// The capture time read in `calendar`'s zone (it was written as local wall-clock time).
    public func takenDate(_ calendar: Calendar = .current) -> Date? {
        guard let t = taken, t.count >= 19 else { return nil }
        let s = Array(t)
        func num(_ a: Int, _ b: Int) -> Int? { Int(String(s[a..<b])) }
        var comps = DateComponents()
        comps.year = num(0, 4); comps.month = num(5, 7); comps.day = num(8, 10)
        comps.hour = num(11, 13); comps.minute = num(14, 16); comps.second = num(17, 19)
        return calendar.date(from: comps)
    }
}

public struct PhotoCluster: Codable, Sendable, Hashable {
    public var c: Int
    public var n: Int
    public var cover: String?

    public init(c: Int, n: Int, cover: String?) {
        self.c = c
        self.n = n
        self.cover = cover
    }
}

/// A browsable category of the archive (`manifest.json` `categories`): a tag, colour or flag carried by at least two
/// photos, how many, a cover photo id and its group (`PhotoCategories.groupOrder`).
public struct PhotoCategory: Codable, Sendable, Hashable, Identifiable {
    public var t: String
    public var n: Int
    public var cover: String?
    public var group: String

    public var id: String { t }

    public init(t: String, n: Int, cover: String?, group: String) {
        self.t = t
        self.n = n
        self.cover = cover
        self.group = group
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(String.self, forKey: .t)
        n = (try? c.decodeIfPresent(Int.self, forKey: .n)).flatMap { $0 } ?? 0
        cover = (try? c.decodeIfPresent(String.self, forKey: .cover)).flatMap { $0 }
        group = (try? c.decodeIfPresent(String.self, forKey: .group)).flatMap { $0 } ?? "things"
    }
}

/// `manifest.json`: every photo newest first, plus the face clusters and the label categories.
public struct PhotoManifest: Codable, Sendable {
    public var version: Int
    public var generated: String?
    public var photos: [PhotoEntry]
    public var clusters: [PhotoCluster]
    public var categories: [PhotoCategory]
    /// Copies the PC script deleted → the photo that stands for each one now (`PhotoLibraryState.applyMerged`).
    public var merged: [String: String]
    /// Near duplicates (bursts, retries of a shot): ids of each group, the PC's best first (`PhotoSimilarGroup`).
    public var similar: [[String]]

    public init(version: Int = 1, generated: String? = nil, photos: [PhotoEntry], clusters: [PhotoCluster] = [],
                categories: [PhotoCategory] = [], merged: [String: String] = [:], similar: [[String]] = []) {
        self.version = version
        self.generated = generated
        self.photos = photos
        self.clusters = clusters
        self.categories = categories
        self.merged = merged
        self.similar = similar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        generated = try c.decodeIfPresent(String.self, forKey: .generated)
        photos = try c.decodeIfPresent([PhotoEntry].self, forKey: .photos) ?? []
        clusters = try c.decodeIfPresent([PhotoCluster].self, forKey: .clusters) ?? []
        categories = ((try? c.decodeIfPresent([PhotoCategory].self, forKey: .categories)) ?? nil) ?? []
        merged = ((try? c.decodeIfPresent([String: String].self, forKey: .merged)) ?? nil) ?? [:]
        similar = ((try? c.decodeIfPresent([[String]].self, forKey: .similar)) ?? nil) ?? []
    }

    public static func decode(_ data: Data) throws -> PhotoManifest {
        try JSONDecoder().decode(PhotoManifest.self, from: data)
    }
}

/// One concept of the search vocabulary (`vocab.json`): English and Italian terms (the first English one is the label) and
/// the prompt its vector came from.
public struct PhotoVocabEntry: Codable, Sendable, Hashable {
    public var it: [String]
    public var en: [String]
    public var prompt: String
    /// Category group of the concept (`PhotoCategories.groupOrder`), nil in vocabularies from before groups.
    public var group: String?

    public init(it: [String], en: [String], prompt: String, group: String? = nil) {
        self.it = it
        self.en = en
        self.prompt = prompt
        self.group = group
    }

    public var terms: [String] { it + en }

    /// The name photos carry and the app shows: the first English term (the first Italian one in a vocabulary without English).
    public var label: String { en.first ?? it.first ?? "" }
}

public struct PhotoVocab: Codable, Sendable {
    public var version: Int
    public var hash: String?
    public var dim: Int
    public var entries: [PhotoVocabEntry]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        hash = try c.decodeIfPresent(String.self, forKey: .hash)
        dim = try c.decodeIfPresent(Int.self, forKey: .dim) ?? 512
        entries = try c.decodeIfPresent([PhotoVocabEntry].self, forKey: .entries) ?? []
    }
}

/// IEEE 754 half-precision floats (the embeddings files), decoded without relying on the `Float16` type.
public enum Half {
    public static func float(_ bits: UInt16) -> Float {
        let sign: UInt32 = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let frac = UInt32(bits & 0x03FF)
        if exp == 0 {
            if frac == 0 { return Float(bitPattern: sign) }
            let v = Float(frac) * 5.9604645e-8 // 2^-24
            return sign != 0 ? -v : v
        }
        if exp == 31 {
            return Float(bitPattern: sign | 0x7F80_0000 | (frac << 13))
        }
        return Float(bitPattern: sign | (UInt32(exp - 15 + 127) << 23) | (frac << 13))
    }

    /// Little-endian float16 values; an odd trailing byte is ignored.
    public static func decode(_ data: Data) -> [Float] {
        let n = data.count / 2
        var out = [Float](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<n {
                out[i] = float(UInt16(b[2 * i]) | (UInt16(b[2 * i + 1]) << 8))
            }
        }
        return out
    }
}
