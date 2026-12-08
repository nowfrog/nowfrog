import Foundation

/// Familiar (0) ↔ Unknown (1) slider (SF familiarity.ts): how much each candidate pool weighs.
/// - radio: YouTube Music's radio of the seed tracks (closest to the user's taste);
/// - similar: top tracks of the seeds' similar artists;
/// - far: top tracks of the similar artists' similar artists (one hop more).
public enum Familiarity {
    public static let defaultValue = 0.3

    /// Fixed points of the linear interpolation, by increasing f.
    private static let stops: [(f: Double, w: PoolWeights)] = [
        (0, PoolWeights(radio: 1, similar: 0, far: 0)),
        (0.5, PoolWeights(radio: 0.5, similar: 0.5, far: 0)),
        (1, PoolWeights(radio: 0.2, similar: 0.3, far: 0.5)),
    ]

    private static func clamp01(_ f: Double) -> Double {
        if !f.isFinite { return defaultValue }
        return min(1, max(0, f))
    }

    /// Pool weights for familiarity `f` (clamped to [0,1]); they add up to 1.
    public static func poolWeights(_ f: Double) -> PoolWeights {
        let x = clamp01(f)
        var i = 0
        while i < stops.count - 2 && x > stops[i + 1].f { i += 1 }
        let a = stops[i], b = stops[i + 1]
        let t = (x - a.f) / (b.f - a.f)
        func lerp(_ p: Double, _ q: Double) -> Double { p + (q - p) * t }
        let radio = lerp(a.w.radio, b.w.radio)
        let similar = lerp(a.w.similar, b.w.similar)
        // The rest goes to the far pool: the sum stays 1 without rounding errors.
        return PoolWeights(radio: radio, similar: similar, far: max(0, 1 - radio - similar))
    }

    /// Saved DiscoverySettings.familiarity value → familiarity in [0,1]; missing or invalid → defaultValue.
    public static func parse(_ raw: String?) -> Double {
        guard let raw, !raw.jsTrimmed().isEmpty else { return defaultValue }
        guard let f = jsParseFloat(raw), f.isFinite else { return defaultValue }
        return clamp01(f)
    }

    /// JavaScript `Number.parseFloat`: the longest numeric prefix after leading whitespace; nil = NaN.
    static func jsParseFloat(_ s: String) -> Double? {
        let scalars = Array(s.unicodeScalars)
        var i = 0
        while i < scalars.count && scalars[i].isJSWhitespace { i += 1 }
        var text = ""
        if i < scalars.count, scalars[i] == "+" || scalars[i] == "-" { text.unicodeScalars.append(scalars[i]); i += 1 }
        let rest = String(String.UnicodeScalarView(scalars[i...]))
        if rest.hasPrefix("Infinity") { return text == "-" ? -.infinity : .infinity }
        func isDigit(_ k: Int) -> Bool { k < scalars.count && ("0"..."9").contains(scalars[k]) }
        var digits = 0
        while isDigit(i) { text.unicodeScalars.append(scalars[i]); i += 1; digits += 1 }
        if i < scalars.count && scalars[i] == "." {
            var j = i + 1
            var frac = ""
            while isDigit(j) { frac.unicodeScalars.append(scalars[j]); j += 1 }
            if digits > 0 || !frac.isEmpty { text += "." + frac; digits += frac.count; i = j }
        }
        guard digits > 0 else { return nil }
        if i < scalars.count && (scalars[i] == "e" || scalars[i] == "E") {
            var j = i + 1
            var exp = "e"
            if j < scalars.count && (scalars[j] == "+" || scalars[j] == "-") { exp.unicodeScalars.append(scalars[j]); j += 1 }
            var expDigits = 0
            while isDigit(j) { exp.unicodeScalars.append(scalars[j]); j += 1; expDigits += 1 }
            if expDigits > 0 { text += exp }
        }
        if text.hasSuffix(".") { text += "0" }
        return Double(text)
    }
}

public struct PoolWeights: Equatable, Sendable {
    public var radio: Double
    public var similar: Double
    public var far: Double
    public init(radio: Double, similar: Double, far: Double) { self.radio = radio; self.similar = similar; self.far = far }
}
