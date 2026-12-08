import Foundation

/// Aurora colours from artwork pixels (SF `core/visual/palette.ts` + `palettes.ts`), bit-for-bit with the JS version.
public enum Palette {
    public struct Rgb: Equatable, Sendable {
        public var r, g, b: Int
        public init(r: Int, g: Int, b: Int) { self.r = r; self.g = g; self.b = b }
    }

    /// Coloured tile gradients (mockup classes .c1 … .c6), also the fallback aurora palettes.
    public struct TilePalette: Sendable { public let base: String; public let image: String; public let accent: String }

    public static let palettes: [TilePalette] = [
        TilePalette(base: "#1B1030", image: "radial-gradient(circle at 30% 30%, rgba(255,138,91,1) 0%, rgba(255,138,91,0) 60%), radial-gradient(circle at 75% 70%, rgba(123,47,247,1) 0%, rgba(123,47,247,0) 65%)", accent: "#7B2FF7"),
        TilePalette(base: "#06162E", image: "radial-gradient(circle at 70% 25%, rgba(56,225,198,1) 0%, rgba(56,225,198,0) 55%), radial-gradient(circle at 20% 80%, rgba(30,91,255,1) 0%, rgba(30,91,255,0) 60%)", accent: "#1E5BFF"),
        TilePalette(base: "#2A0F14", image: "radial-gradient(circle at 40% 60%, rgba(255,210,90,1) 0%, rgba(255,210,90,0) 55%), radial-gradient(circle at 85% 15%, rgba(255,61,127,1) 0%, rgba(255,61,127,0) 50%)", accent: "#FF3D7F"),
        TilePalette(base: "#071E16", image: "radial-gradient(circle at 25% 70%, rgba(91,230,140,1) 0%, rgba(91,230,140,0) 55%), radial-gradient(circle at 80% 20%, rgba(30,139,255,1) 0%, rgba(30,139,255,0) 55%)", accent: "#1E8BFF"),
        TilePalette(base: "#0E0E14", image: "radial-gradient(circle at 50% 40%, rgba(245,245,247,1) 0%, rgba(245,245,247,0) 35%), linear-gradient(200deg, #3A3A48 0%, #0E0E14 100%)", accent: "#3A3A48"),
        TilePalette(base: "#200A1E", image: "radial-gradient(circle at 25% 25%, rgba(255,91,209,1) 0%, rgba(255,91,209,0) 55%), radial-gradient(circle at 80% 80%, rgba(255,179,91,1) 0%, rgba(255,179,91,0) 55%)", accent: "#FF5BD1"),
    ]

    static let maxLuminance = 0.33
    static let grid = 9
    static let nearBlack = 18
    static let minLitShare = 0.1

    /// mulberry32 with a fixed seed (same input, same result).
    struct Mulberry32 {
        var a: UInt32
        mutating func next() -> Double {
            a = a &+ 0x6d2b79f5
            var t = a
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4294967296
        }
    }

    private static func sq(_ x: Double) -> Double { x * x }
    /// JS Math.round: half up.
    static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    private static func dropBlackBars(_ pixels: [Int]) -> [Int] {
        let n = pixels.count / 3
        var lit: [Int] = []
        for i in 0..<n {
            let r = pixels[i * 3], g = pixels[i * 3 + 1], b = pixels[i * 3 + 2]
            if r >= nearBlack || g >= nearBlack || b >= nearBlack { lit += [r, g, b] }
        }
        return Double(lit.count / 3) >= Double(n) * minLitShare ? lit : pixels
    }

    /// Up to `k` dominant colours by k-means (k-means++ init, fixed seed, ≤ 10 iterations), most frequent first.
    public static func quantize(_ all: [Int], _ k: Int) -> [Rgb] {
        if all.count / 3 == 0 || k < 1 { return [] }
        let p = dropBlackBars(all).map(Double.init)
        let n = p.count / 3
        var rand = Mulberry32(a: 0x5f0f10c)
        let kk = min(k, n)
        var centers: [[Double]] = []
        let first = Int((rand.next() * Double(n)).rounded(.down))
        centers.append([p[first * 3], p[first * 3 + 1], p[first * 3 + 2]])
        var minD = [Double](repeating: .infinity, count: n)
        while centers.count < kk {
            let c = centers[centers.count - 1]
            var total = 0.0
            for i in 0..<n {
                let d = sq(p[i * 3] - c[0]) + sq(p[i * 3 + 1] - c[1]) + sq(p[i * 3 + 2] - c[2])
                if d < minD[i] { minD[i] = d }
                total += minD[i]
            }
            if total == 0 { break }
            var target = rand.next() * total
            var pick = n - 1
            for i in 0..<n {
                target -= minD[i]
                if target < 0 { pick = i; break }
            }
            centers.append([p[pick * 3], p[pick * 3 + 1], p[pick * 3 + 2]])
        }
        var assign = [Int](repeating: -1, count: n)
        var counts = [Int](repeating: 0, count: centers.count)
        for _ in 0..<10 {
            var changed = false
            counts = [Int](repeating: 0, count: centers.count)
            var sums = [[Double]](repeating: [0, 0, 0], count: centers.count)
            for i in 0..<n {
                let r = p[i * 3], g = p[i * 3 + 1], b = p[i * 3 + 2]
                var best = 0, bestD = Double.infinity
                for j in 0..<centers.count {
                    let d = sq(r - centers[j][0]) + sq(g - centers[j][1]) + sq(b - centers[j][2])
                    if d < bestD { bestD = d; best = j }
                }
                if assign[i] != best { changed = true }
                assign[i] = best
                counts[best] += 1
                sums[best][0] += r; sums[best][1] += g; sums[best][2] += b
            }
            for j in 0..<centers.count where counts[j] > 0 {
                centers[j] = [sums[j][0] / Double(counts[j]), sums[j][1] / Double(counts[j]), sums[j][2] / Double(counts[j])]
            }
            if !changed { break }
        }
        return centers.enumerated()
            .filter { counts[$0.offset] > 0 }
            .sorted { counts[$0.offset] != counts[$1.offset] ? counts[$0.offset] > counts[$1.offset] : $0.offset < $1.offset }
            .map { Rgb(r: Int(jsRound($0.element[0])), g: Int(jsRound($0.element[1])), b: Int(jsRound($0.element[2]))) }
    }

    static func clamp255(_ x: Double) -> Int { Int(max(0, min(255, jsRound(x)))) }

    public static func toHex(_ c: Rgb) -> String {
        "#" + [c.r, c.g, c.b].map { v -> String in
            let h = String(max(0, min(255, v)), radix: 16)
            return h.count == 1 ? "0" + h : h
        }.joined()
    }

    public static func hexToRgb(_ hex: String) -> Rgb {
        let s = Array(hex.utf8)
        func byte(_ i: Int) -> Int { guard s.count >= i + 2 else { return 0 }; return Int(String(decoding: s[i..<i + 2], as: UTF8.self), radix: 16) ?? 0 }
        return Rgb(r: byte(1), g: byte(3), b: byte(5))
    }

    /// WCAG relative luminance.
    public static func luminance(_ c: Rgb) -> Double {
        func lin(_ v: Int) -> Double {
            let x = Double(max(0, min(255, v))) / 255
            return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    static func rgbToHsl(_ c: Rgb) -> (h: Double, s: Double, l: Double) {
        let rn = Double(c.r) / 255, gn = Double(c.g) / 255, bn = Double(c.b) / 255
        let mx = max(rn, gn, bn), mn = min(rn, gn, bn)
        let l = (mx + mn) / 2, d = mx - mn
        if d == 0 { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        let h: Double
        if mx == rn { h = ((gn - bn) / d + 6).truncatingRemainder(dividingBy: 6) }
        else if mx == gn { h = (bn - rn) / d + 2 }
        else { h = (rn - gn) / d + 4 }
        return (h * 60, s, l)
    }

    static func hslToRgb(_ h: Double, _ s: Double, _ l: Double) -> Rgb {
        let hh = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((hh / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r, g, b): (Double, Double, Double) =
            hh < 60 ? (c, x, 0) : hh < 120 ? (x, c, 0) : hh < 180 ? (0, c, x) : hh < 240 ? (0, x, c) : hh < 300 ? (x, 0, c) : (c, 0, x)
        return Rgb(r: clamp255((r + m) * 255), g: clamp255((g + m) * 255), b: clamp255((b + m) * 255))
    }

    static func darkened(_ h: Double, _ s: Double, _ l: Double) -> Rgb {
        var ll = max(0, min(1, l))
        var c = hslToRgb(h, s, ll)
        while luminance(c) > maxLuminance && ll > 0 {
            ll = max(0, ll - 0.01)
            c = hslToRgb(h, s, ll)
        }
        return c
    }

    static func dist(_ a: Rgb, _ b: Rgb) -> Double { (sq(Double(a.r - b.r)) + sq(Double(a.g - b.g)) + sq(Double(a.b - b.b))).squareRoot() }
    static func chroma(_ c: Rgb) -> Int { max(c.r, c.g, c.b) - min(c.r, c.g, c.b) }

    static let lightnessSteps = [1, 0.84, 0.7, 0.58, 0.47, 0.37, 0.29, 0.22, 0.16]
    static let hueShifts: [Double] = [0, 14, -14]

    /// Nine `#rrggbb` colours for the 3×3 aurora mesh: luminance ≤ 0.33, distinct, the three darkest in the bottom
    /// row, the most chromatic of the others in the centre. No dominants: nine dark greys.
    public static func auroraColors(_ dominant: [Rgb]) -> [String] {
        let bases = dominant.prefix(4).map(rgbToHsl)
        if bases.isEmpty { return arrange((0..<grid).map { i in Rgb(r: 70 - i * 6, g: 70 - i * 6, b: 70 - i * 6) }) }
        var pool: [Rgb] = []
        for shift in hueShifts {
            for step in lightnessSteps {
                for b in bases {
                    let s = shift == 0 || b.s < 0.05 ? b.s : min(1, b.s * 0.85 + 0.1)
                    pool.append(darkened(b.h + shift, s, b.l * step))
                }
            }
        }
        var picked: [Rgb] = []
        var minDist = 28.0
        while picked.count < grid && minDist >= 0 {
            for c in pool {
                if picked.count >= grid { break }
                if picked.allSatisfy({ dist($0, c) >= minDist }) { picked.append(c) }
            }
            minDist -= 8
        }
        var i = 0
        while picked.count < grid {
            let g = min(80, 8 + i * 9)
            picked.append(Rgb(r: g, g: g, b: g))
            i += 1
        }
        return arrange(picked)
    }

    static func arrange(_ colors: [Rgb]) -> [String] {
        // stable sort by luminance, brightest first (JS Array.prototype.sort is stable)
        let byLum = colors.prefix(grid).enumerated()
            .sorted { let la = luminance($0.element), lb = luminance($1.element); return la != lb ? la > lb : $0.offset < $1.offset }
            .map(\.element)
        let top = Array(byLum.prefix(grid - 3)), bottom = Array(byLum.suffix(from: grid - 3))
        var center = 0
        for i in 1..<top.count where chroma(top[i]) > chroma(top[center]) { center = i }
        let mid = top[center]
        let rest = top.enumerated().filter { $0.offset != center }.map(\.element)
        return [rest[0], rest[1], rest[2], rest[3], mid, rest[4], bottom[0], bottom[1], bottom[2]].map(toHex)
    }

    /// FNV-1a 32 over UTF-16 code units.
    static func hash(_ seed: String) -> UInt32 {
        var h: UInt32 = 0x811c9dc5
        for u in seed.utf16 { h ^= UInt32(u); h = h &* 0x01000193 }
        return h
    }

    nonisolated(unsafe) private static let rgbaOne = try! NSRegularExpression(pattern: #"rgba\(([0-9]+),\s*([0-9]+),\s*([0-9]+),\s*1\)"#)
    nonisolated(unsafe) private static let hexWord = try! NSRegularExpression(pattern: #"#([0-9a-fA-F]{6})\b"#)

    static func paletteColors(_ index: Int) -> [Rgb] {
        let p = palettes[index]
        var out: [Rgb] = []
        func add(_ c: Rgb) { if !out.contains(c) { out.append(c) } }
        add(hexToRgb(p.accent))
        let ns = p.image as NSString, all = NSRange(location: 0, length: ns.length)
        for m in rgbaOne.matches(in: p.image, range: all) {
            add(Rgb(r: Int(ns.substring(with: m.range(at: 1)))!, g: Int(ns.substring(with: m.range(at: 2)))!, b: Int(ns.substring(with: m.range(at: 3)))!))
        }
        for m in hexWord.matches(in: p.image, range: all) { add(hexToRgb("#" + ns.substring(with: m.range(at: 1)))) }
        add(hexToRgb(p.base))
        return out
    }

    /// Aurora colours when the artwork is missing or unreadable: a fixed palette picked by a stable hash of the seed.
    public static func fallbackAuroraColors(_ seed: String) -> [String] {
        auroraColors(paletteColors(Int(hash(seed) % UInt32(palettes.count))))
    }
}
