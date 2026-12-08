import Foundation

/// Geometry of the Stats charts (bars, circular clock, mood wave, rings): SF `core/visual/chartGeometry.ts`.
public enum ChartGeometry {
    /// Bar heights 0...1 against the maximum value; all 0 if the maximum is 0. Negative and non-finite values = 0.
    public static func barScales(_ values: [Double]) -> [Double] {
        let clean = values.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        let top = clean.max() ?? 0
        return clean.map { top > 0 ? $0 / top : 0 }
    }

    /// Sector of the circle (diameter `size`, origin top-left) holding the point (x, y): sector 0 starts at 12
    /// o'clock and sectors go clockwise. nil in the centre hole (radius < `innerRatio` of the radius) and outside.
    public static func sectorAt(x: Double, y: Double, size: Double, sectors: Int, innerRatio: Double) -> Int? {
        guard size > 0, sectors >= 1 else { return nil }
        let r = size / 2
        let dx = x - r
        let dy = y - r
        let dist = (dx * dx + dy * dy).squareRoot()
        if dist > r || dist < r * innerRatio { return nil }
        // angle from 12 o'clock, clockwise (screen y grows downwards)
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * Double.pi }
        // a hair of tolerance: a point exactly on a boundary (3 o'clock with 24 sectors) falls in the sector starting there
        let raw = (angle / (2 * Double.pi)) * Double(sectors) + 1e-9
        return Int(raw.rounded(.down)) % sectors
    }

    /// Smooth curve of `samples` points from a series with holes: nils are filled with the line between the known
    /// neighbours (at the edges the neighbour is copied), then sampled with cosine interpolation. All nil (or empty):
    /// empty array.
    public static func smoothCurve(_ values: [Double?], samples: Int) -> [Double] {
        let known = values.indices.filter { values[$0].map(\.isFinite) ?? false }
        guard !known.isEmpty, samples >= 1 else { return [] }
        let filled: [Double] = values.indices.map { i in
            if let v = values[i], v.isFinite { return v }
            let next = known.first { $0 > i }
            let prev = known.last { $0 < i }
            guard let prev else { return values[next!]! }
            guard let next else { return values[prev]! }
            let a = values[prev]!
            let b = values[next]!
            return a + (b - a) * Double(i - prev) / Double(next - prev)
        }
        let n = filled.count
        var out: [Double] = []
        out.reserveCapacity(samples)
        for s in 0..<samples {
            let pos = samples == 1 || n == 1 ? 0 : Double(s) / Double(samples - 1) * Double(n - 1)
            let i = min(Int(pos.rounded(.down)), n - 1)
            let mu = pos - Double(i)
            let a = filled[i]
            if mu == 0 || i + 1 >= n {
                out.append(a)
                continue
            }
            let b = filled[i + 1]
            let mu2 = (1 - cos(mu * Double.pi)) / 2
            out.append(a * (1 - mu2) + b * mu2)
        }
        return out
    }

    /// Rotations (degrees, 0–180 each) of the two halves of a progress ring: the first covers 0–180° (right half),
    /// the second 180–360° (left half). `progress` is clamped to 0...1.
    public static func ringHalves(_ progress: Double) -> (first: Double, second: Double) {
        let p = progress.isFinite ? min(1, max(0, progress)) : 0
        let angle = p * 360
        return (min(angle, 180), max(angle - 180, 0))
    }

    /// Integer with thousands separated by `group`, grouping only from `minGrouping` digits before the last three
    /// (CLDR minimumGroupingDigits: Italian 2, «1000» but «10.000»; English 1, «1,000»).
    public static func groupDigits(_ n: Int, group: String, minGrouping: Int = 1) -> String {
        let digits = String(n.magnitude)
        let sign = n < 0 ? "-" : ""
        if digits.count < 3 + max(1, minGrouping) { return sign + digits }
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0 && (digits.count - i) % 3 == 0 { out += group }
            out.append(ch)
        }
        return sign + out
    }

    /// Same as the Int version, rounding half away from zero like JS `Math.round` for counting values; non-finite = 0.
    public static func groupDigits(_ n: Double, group: String, minGrouping: Int = 1) -> String {
        // JS Math.round: halves go towards +infinity
        let v = n.isFinite ? (n + 0.5).rounded(.down) : 0
        return groupDigits(Int(v), group: group, minGrouping: minGrouping)
    }

    /// Thousands separator and minimum grouping digits of a number format (`SFFormats.number`): the separator from
    /// 1,000,000; 1000 without separator = minGrouping 2 (Italian), otherwise 1.
    public static func digitGrouping(_ format: (Double) -> String) -> (group: String, minGrouping: Int) {
        let group = format(1_000_000).first { !$0.isNumber }.map(String.init) ?? ""
        let grouped = format(1000).contains(group)
        return (group, !group.isEmpty && !grouped ? 2 : 1)
    }
}
