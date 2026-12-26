import Foundation

/// Travel numbers worked out on the phone from the days of the photos in each unit (atlas.json's `days`), nothing
/// else: no position leaves the phone, none is even read (the farthest place uses the unit's outline from shapes.json).
///
/// - Days abroad: distinct days with a photo in a unit outside the home country.
/// - A trip: days abroad in a row; up to `maxGap` days without any photo are bridged (nobody photographs every day),
///   a day with photos at home ends it.
/// - Trip of the year: the longest trip that started in that year.
/// - Farthest place: the visited unit (or country) whose outline's centre is farthest from home.
public struct AtlasTravelStats: Sendable, Equatable {
    public struct Trip: Sendable, Equatable {
        public var start: String
        public var end: String
        /// Calendar days from start to end, both included.
        public var length: Int
        /// Days with photos abroad.
        public var photoDays: Int
        /// Countries visited, in order of first day.
        public var countries: [String]
    }

    public struct Farthest: Sendable, Equatable {
        public var id: String
        public var name: String
        public var country: String
        public var kilometres: Double
    }

    public var home: String
    public var daysAbroad: Int
    public var trips: [Trip]
    public var longest: Trip?
    public var farthest: Farthest?
    /// What could not be worked out, and why (shown instead of the number).
    public var missing: [String]

    public static let maxGap = 2

    /// Trip of `year`: the longest one that started in it.
    public func tripOfYear(_ year: Int) -> Trip? {
        Self.longestOf(trips.filter { $0.start.hasPrefix(String(format: "%04d-", year)) })
    }

    /// `centers`: each visited unit's (or country's) outline centre, by id; `home`: the home country (Italy).
    public static func compute(_ file: AtlasFile, home: String = "ITA", centers: [String: AtlasPoint] = [:],
                               homePoint: AtlasPoint? = nil) -> AtlasTravelStats {
        var missing: [String] = []
        var homeDays = Set<Int>()
        var abroad: [Int: Set<String>] = [:]
        var dated = false
        for u in file.units {
            for d in u.days {
                guard let n = dayNumber(d) else { continue }
                dated = true
                if u.c == home { homeDays.insert(n) } else { abroad[n, default: []].insert(u.c) }
            }
        }
        if !dated { missing.append("Days abroad and trips need photo dates, and the places have none.") }
        var trips: [Trip] = []
        var current: [Int] = []
        func close() {
            guard let first = current.first, let last = current.last else { return }
            var countries: [String] = []
            for d in current {
                for c in (abroad[d] ?? []).sorted() where !countries.contains(c) { countries.append(c) }
            }
            trips.append(Trip(start: dayString(first), end: dayString(last), length: last - first + 1,
                              photoDays: current.count, countries: countries))
            current = []
        }
        for d in abroad.keys.sorted() {
            if let last = current.last {
                let homeBetween = homeDays.contains { $0 > last && $0 < d }
                // a day with photos both at home and abroad (a flight back) does not end the trip on its own
                if d - last - 1 > maxGap || homeBetween { close() }
            }
            current.append(d)
        }
        close()

        var farthest: Farthest?
        if let homePoint {
            for u in file.units where u.c != home {
                guard let p = centers[u.id] ?? centers[u.c] else { continue }
                let km = distanceKm(homePoint, p)
                if km > (farthest?.kilometres ?? -1) {
                    farthest = Farthest(id: u.id, name: u.name, country: u.c, kilometres: km)
                }
            }
            for c in file.markedCountries where c != home {
                guard let p = centers[c] else { continue }
                let km = distanceKm(homePoint, p)
                if km > (farthest?.kilometres ?? -1) {
                    farthest = Farthest(id: c, name: file.country(c)?.name ?? c, country: c, kilometres: km)
                }
            }
            if farthest == nil, file.units.contains(where: { $0.c != home }) {
                missing.append("The farthest place needs the outlines of the places abroad.")
            }
        } else {
            missing.append("The farthest place needs a home place (a unit with photos in \(home)).")
        }
        return AtlasTravelStats(home: home, daysAbroad: abroad.count, trips: trips, longest: longestOf(trips),
                                farthest: farthest, missing: missing)
    }

    static func longestOf(_ trips: [Trip]) -> Trip? {
        trips.min { a, b in
            (a.length, a.photoDays, b.start) > (b.length, b.photoDays, a.start)
        }
    }

    /// Home: the unit of the home country with the most days of photos (where Andrea lives, without asking).
    public static func homeUnit(_ file: AtlasFile, home: String = "ITA") -> String? {
        file.units.filter { $0.c == home && !$0.days.isEmpty }
            .max { ($0.days.count, $1.id) < ($1.days.count, $0.id) }?.id
    }

    /// Great-circle distance, km.
    public static func distanceKm(_ a: AtlasPoint, _ b: AtlasPoint) -> Double {
        let r = 6371.0088
        let la1 = a.lat * .pi / 180, la2 = b.lat * .pi / 180
        let dla = la2 - la1, dlo = (b.lon - a.lon) * .pi / 180
        let h = sin(dla / 2) * sin(dla / 2) + cos(la1) * cos(la2) * sin(dlo / 2) * sin(dlo / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }

    // MARK: days

    /// Days since 1970-01-01 of "YYYY-MM-DD" (proleptic Gregorian), nil when malformed.
    public static func dayNumber(_ s: String) -> Int? {
        let parts = s.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        // Howard Hinnant's days_from_civil
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// "YYYY-MM-DD" of a day number.
    public static func dayString(_ n: Int) -> String {
        let z = n + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}

// MARK: - Replay, year by year

extension AtlasFile {
    /// The places as they were at the end of `year`: units first visited by then, with only their days up to it.
    /// Undated photos and marks by hand are not in a year: they appear with "now" only.
    public func through(year: Int) -> AtlasFile {
        let limit = String(format: "%04d-12-31", year)
        var out = self
        out.units = units.compactMap { u in
            let days = u.days.filter { $0 <= limit }
            guard !days.isEmpty else { return nil }
            var v = u
            v.days = days
            v.manual = false
            // the share of photos taken by then (the file has no date per photo)
            let n = u.days.isEmpty ? 0 : Int((Double(u.photos.count) * Double(days.count) / Double(u.days.count)).rounded(.up))
            v.photos = Array(u.photos.suffix(max(1, n)))
            return v
        }
        out.markedCountries = []
        out.markedRegions = []
        return out
    }
}

/// The "replay" button: the globe coloured year by year, from the year of the first visit to now.
public enum AtlasReplay {
    /// The years to show, oldest first, ending with `now` (empty without dated visits).
    public static func years(_ file: AtlasFile, now: Int) -> [Int] {
        guard let first = AtlasStats.years(file).last else { return [] }
        let last = max(now, first)
        return Array(first...last)
    }
}
