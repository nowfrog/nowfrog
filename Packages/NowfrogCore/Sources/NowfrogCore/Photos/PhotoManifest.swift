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

    public init(id: String, path: String, taken: String?, kind: String, w: Int? = nil, h: Int? = nil, pack: String? = nil,
                off: Int = 0, len: Int = 0, place: String? = nil, gps: [Double]? = nil, text: String? = nil, faces: [PhotoFace] = [],
                cam: String? = nil, lens: String? = nil) {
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

/// `manifest.json`: every photo newest first, plus the face clusters.
public struct PhotoManifest: Codable, Sendable {
    public var version: Int
    public var generated: String?
    public var photos: [PhotoEntry]
    public var clusters: [PhotoCluster]

    public init(version: Int = 1, generated: String? = nil, photos: [PhotoEntry], clusters: [PhotoCluster] = []) {
        self.version = version
        self.generated = generated
        self.photos = photos
        self.clusters = clusters
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        generated = try c.decodeIfPresent(String.self, forKey: .generated)
        photos = try c.decodeIfPresent([PhotoEntry].self, forKey: .photos) ?? []
        clusters = try c.decodeIfPresent([PhotoCluster].self, forKey: .clusters) ?? []
    }

    public static func decode(_ data: Data) throws -> PhotoManifest {
        try JSONDecoder().decode(PhotoManifest.self, from: data)
    }
}

/// One concept of the search vocabulary (`vocab.json`): Italian and English terms and the prompt its vector came from.
public struct PhotoVocabEntry: Codable, Sendable, Hashable {
    public var it: [String]
    public var en: [String]
    public var prompt: String

    public init(it: [String], en: [String], prompt: String) {
        self.it = it
        self.en = en
        self.prompt = prompt
    }

    public var terms: [String] { it + en }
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
