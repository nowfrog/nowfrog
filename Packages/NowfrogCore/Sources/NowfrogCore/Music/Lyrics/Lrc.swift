import Foundation

/// LRC parsing (SF `core/lyrics/lrc.ts`).
public enum Lrc {
    // Digits are capped (SF accepts any): the text comes from the network and Int arithmetic traps on overflow.
    // 6 digits of minutes is ~1.9 years, 7 of offset ~2.8 hours: no real LRC comes close.
    private static let tag = try! NSRegularExpression(pattern: #"\[(\d{1,6}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#, options: [.anchorsMatchLines])
    private static let offset = try! NSRegularExpression(pattern: #"^\[offset:\s*([+-]?\d{1,7})\s*\]\s*$"#, options: [.caseInsensitive])

    /// Decimal fraction in ms: ".5" = 500, ".51" = 510, ".123" = 123.
    private static func fractionMs(_ frac: String?) -> Int {
        guard let frac, !frac.isEmpty else { return 0 }
        return Int(frac.padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
    }

    /// One line per time tag (also several tags on a line), sorted by time (stable); metadata ignored; a positive
    /// [offset:±ms] brings the lyrics earlier, so it is subtracted (never below 0). Empty lines stay (pauses).
    public static func parse(_ lrc: String) -> [LyricLine] {
        var out: [LyricLine] = []
        var offsetMs = 0
        // "\r\n" is one Character in Swift: split on the scalars (SF /\r?\n/)
        for raw in lrc.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
            let full = NSRange(location: 0, length: line.length)
            if let m = offset.firstMatch(in: line as String, range: full) {
                offsetMs = Int(line.substring(with: m.range(at: 1)).replacingOccurrences(of: "+", with: "")) ?? 0
                continue
            }
            var times: [Int] = []
            var pos = 0
            while let m = tag.firstMatch(in: line as String, options: [.anchored], range: NSRange(location: pos, length: line.length - pos)) {
                let min = Int(line.substring(with: m.range(at: 1))) ?? 0
                let sec = Int(line.substring(with: m.range(at: 2))) ?? 0
                let frac = m.range(at: 3).location == NSNotFound ? nil : line.substring(with: m.range(at: 3))
                times.append(min * 60_000 + sec * 1000 + fractionMs(frac))
                pos = m.range.location + m.range.length
            }
            if times.isEmpty { continue }
            let text = line.substring(from: pos).trimmingCharacters(in: .whitespacesAndNewlines)
            for t in times { out.append(LyricLine(timeMs: t, text: text)) }
        }
        return out.map { LyricLine(timeMs: max(0, $0.timeMs - offsetMs), text: $0.text) }
            .enumerated().sorted { $0.element.timeMs != $1.element.timeMs ? $0.element.timeMs < $1.element.timeMs : $0.offset < $1.offset }
            .map(\.element)
    }

    /// Index of the active line (last with timeMs ≤ position); -1 before the first line.
    public static func activeLineIndex(_ lines: [LyricLine], _ positionMs: Int) -> Int {
        var lo = 0, hi = lines.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if lines[mid].timeMs <= positionMs { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }
}
