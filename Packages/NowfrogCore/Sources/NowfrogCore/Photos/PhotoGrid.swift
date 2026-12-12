import Foundation

/// One month of the grid (photos newest first, consecutive by `taken`).
public struct PhotoMonthSection: Sendable, Equatable, Identifiable {
    public var id: String
    public var year: Int?
    public var month: Int?
    public var title: String
    /// Indices into the photo list the sections were built from.
    public var indices: [Int]
}

public enum PhotoGrid {
    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                             "October", "November", "December"]

    /// Month sections in list order; photos without a date are gathered in a last "Undated" section.
    public static func sections(_ photos: [PhotoEntry]) -> [PhotoMonthSection] {
        sections(photos, indices: Array(photos.indices))
    }

    /// Month sections of some of the photos (a filtered list, in its order); indices stay those of `photos`.
    public static func sections(_ photos: [PhotoEntry], indices: [Int]) -> [PhotoMonthSection] {
        var out: [PhotoMonthSection] = []
        var undated: [Int] = []
        for i in indices {
            let p = photos[i]
            guard let y = p.year, let m = p.month, (1...12).contains(m) else {
                undated.append(i)
                continue
            }
            let id = String(format: "%04d-%02d", y, m)
            if out.last?.id == id {
                out[out.count - 1].indices.append(i)
            } else {
                out.append(PhotoMonthSection(id: id, year: y, month: m, title: "\(monthNames[m - 1]) \(y)", indices: [i]))
            }
        }
        if !undated.isEmpty {
            out.append(PhotoMonthSection(id: "undated", year: nil, month: nil, title: "Undated", indices: undated))
        }
        return out
    }
}

/// Byte ranges of thumbnails inside a pack, merged so a screenful of thumbnails costs a few requests.
public enum PhotoRanges {
    public struct Merged: Sendable, Equatable {
        public var start: Int
        /// Exclusive.
        public var end: Int
        /// Indices into the input, in input order.
        public var members: [Int]
    }

    /// Ranges closer than `maxGap` are fetched together while the span stays within `maxSpan`.
    public static func coalesce(_ ranges: [(off: Int, len: Int)], maxGap: Int, maxSpan: Int) -> [Merged] {
        let order = ranges.indices.sorted { ranges[$0].off < ranges[$1].off }
        var out: [Merged] = []
        for i in order {
            let r = ranges[i]
            let end = r.off + r.len
            if var last = out.last, r.off - last.end <= maxGap, max(end, last.end) - last.start <= maxSpan {
                last.end = max(last.end, end)
                last.members.append(i)
                out[out.count - 1] = last
            } else {
                out.append(Merged(start: r.off, end: end, members: [i]))
            }
        }
        return out.map { m in
            var m = m
            m.members.sort()
            return m
        }.sorted { $0.start < $1.start }
    }
}
