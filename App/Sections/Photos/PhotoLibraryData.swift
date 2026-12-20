import Foundation
import NowfrogCore

/// Where Photos can go: a collection of photos, or a screen listing collections.
enum PhotosRoute: Hashable {
    case favorites, videos, recent, undated
    /// Groups of near duplicates, to keep the best of each.
    case duplicates
    /// Deleted photos, for 30 days.
    case recentlyDeleted
    case album(String)
    case person(Int)
    /// A whole place name ("Taormina, IT").
    case place(String)
    case country(String)
    /// A category's text (tag, colour or flag).
    case category(String)
    case camera(String)
    /// Every result of a search.
    case search(String, PhotoFilter)
    case allAlbums, allPeople, places
    case categoryGroup(String)
}

/// One month of the Library (Months view): its key photo and its photos, newest first.
struct PhotoMonthCard: Identifiable, Hashable {
    let id: String
    let year: Int
    let month: Int
    let key: Int
    let indices: [Int]
    let places: [String]

    var count: Int { indices.count }
    /// The oldest photo: where the All grid opens when the card is tapped.
    var first: Int { indices.last ?? key }
    var monthName: String { PhotoMonthCard.names[max(0, min(11, month - 1))] }
    var title: String { "\(monthName) \(year)" }

    static let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                        "November", "December"]
}

/// One year of the Library (Years view).
struct PhotoYearCard: Identifiable, Hashable {
    var id: Int { year }
    let year: Int
    var months: [PhotoMonthCard]
    var key: Int = 0
    var count: Int = 0
    var places: [String] = []
}

/// A place of the archive: its photos' count, mean position and newest thumbnail.
struct PhotoPlaceSpot: Identifiable, Hashable, Sendable {
    var id: String { place }
    let place: String
    let count: Int
    let lat: Double?
    let lon: Double?
    let cover: String?

    var city: String {
        guard let r = place.range(of: ", ", options: .backwards) else { return place }
        return String(place[..<r.lowerBound])
    }
}

/// What the Collections page needs, built once per manifest off the main thread.
struct PhotoDerived: Sendable {
    var members: [String: [Int]] = [:]
    var categories: [PhotoCategory] = []
    var places: [PhotoPlaceSpot] = []

    static func build(photos: [PhotoEntry], extras: PhotoManifestExtras) -> PhotoDerived {
        var d = PhotoDerived()
        var text: [String: (t: String, group: String)] = [:]
        for (i, p) in photos.enumerated() {
            var keys = Set<String>()
            func add(_ t: String, _ group: String) {
                let k = t.lowercased()
                guard !k.isEmpty, keys.insert(k).inserted else { return }
                if text[k] == nil { text[k] = (t, group) }
            }
            for t in extras.tags[p.id] ?? [] { add(t.t, "things") }
            for c in extras.colors[p.id] ?? [] { add(c, "colors") }
            for f in extras.flags[p.id] ?? [] { add(f, PhotoCategories.flagGroup(f)) }
            for k in keys { d.members[k, default: []].append(i) }
        }
        let members = d.members
        func cover(_ k: String) -> String? {
            let list = members[k] ?? []
            return list.first(where: { photos[$0].hasThumbnail }).map { photos[$0].id }
        }
        if extras.categories.isEmpty {
            d.categories = text.compactMap { k, v in
                let n = members[k]?.count ?? 0
                return n >= 2 ? PhotoCategory(t: v.t, n: n, cover: cover(k), group: v.group) : nil
            }
        } else {
            let ids = Set(photos.map(\.id))
            d.categories = extras.categories.map { c in
                let n = members[c.key]?.count ?? c.n
                let cv = c.cover.flatMap { ids.contains($0) ? $0 : nil } ?? cover(c.key)
                return PhotoCategory(t: c.t, n: n, cover: cv, group: c.group)
            }
        }
        d.categories.sort { $0.n != $1.n ? $0.n > $1.n : $0.t < $1.t }

        struct Acc {
            var n = 0
            var lat = 0.0, lon = 0.0, g = 0
            var cover: String?
        }
        var acc: [String: Acc] = [:]
        for p in photos {
            guard let place = p.place, !place.isEmpty else { continue }
            var a = acc[place] ?? Acc()
            a.n += 1
            if let g = p.gps, g.count == 2 {
                a.lat += g[0]
                a.lon += g[1]
                a.g += 1
            }
            if a.cover == nil, p.hasThumbnail { a.cover = p.id }
            acc[place] = a
        }
        d.places = acc.map { k, a in
            PhotoPlaceSpot(place: k, count: a.n, lat: a.g > 0 ? a.lat / Double(a.g) : nil,
                           lon: a.g > 0 ? a.lon / Double(a.g) : nil, cover: a.cover)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.place < $1.place }
        return d
    }
}

/// When the phone first saw each photo (`photos-seen.json` in Application Support): the manifest has no "added" date,
/// so Recently Added is what arrived after the first sync.
enum PhotoSeen {
    private struct File: Codable {
        var baseline: Double
        var seen: [String: Double]
    }

    /// Records new ids; returns the ids that arrived after the baseline in the last 60 days, with their time.
    static func update(_ url: URL, ids: [String]) -> [String: Double] {
        let now = Date().timeIntervalSince1970
        guard var f = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(File.self, from: $0) }) else {
            let f = File(baseline: now, seen: Dictionary(ids.map { ($0, now) }, uniquingKeysWith: { a, _ in a }))
            write(f, url)
            return [:]
        }
        var changed = false
        for id in ids where f.seen[id] == nil {
            f.seen[id] = now
            changed = true
        }
        if changed { write(f, url) }
        let cutoff = now - 60 * 86_400
        return f.seen.filter { $0.value > f.baseline && $0.value > cutoff }
    }

    private static func write(_ f: File, _ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(f) { try? d.write(to: url, options: .atomic) }
    }
}
