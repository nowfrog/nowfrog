import Foundation

/// Background of cover pages: `SF/src/core/visual/pageColor.ts` (+ `luminance`, `toHex`, `hexToRgb` of palette.ts).
/// The bottom band of the artwork, darkened until white text has at least 5.5:1 contrast.
public enum PageColor {
    public struct RGB: Equatable, Sendable { public var r, g, b: Double }
    /// A band read for one image of the cover: still pending, failed, or read.
    public enum Band: Sendable { case pending, failed, read([Double]) }

    public static let fallback = "#1C1C1E"
    public static let minContrast = 5.5
    public static let onColorSecondaryAlpha = 0.72
    static let maxLuminance = 1.05 / minContrast - 0.05

    static func clamp255(_ x: Double) -> Double { max(0, min(255, (x + 0.5).rounded(.down))) }

    public static func luminance(_ c: RGB) -> Double {
        func lin(_ v: Double) -> Double {
            let x = clamp255(v) / 255
            return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    public static func hex(_ c: RGB) -> String {
        "#" + [c.r, c.g, c.b].map { String(format: "%02x", Int(clamp255($0))) }.joined()
    }

    public static func rgb(_ hex: String) -> RGB {
        // "#rrggbb"; anything shorter (or not hex) reads as black instead of trapping on the index
        let s = Array(hex.dropFirst())
        guard s.count >= 6 else { return RGB(r: 0, g: 0, b: 0) }
        func part(_ i: Int) -> Double { Double(Int(String(s[i..<i + 2]), radix: 16) ?? 0) }
        return RGB(r: part(0), g: part(2), b: part(4))
    }

    /// Average of the last `rows` pixel rows ([r, g, b, …], size × size); default about a sixth.
    public static func bottomBandColor(_ pixels: [Double], size: Int, rows: Int? = nil) -> [Double]? {
        guard size > 0, pixels.count >= size * size * 3 else { return nil }
        let n = max(1, min(size, rows ?? Int((Double(size) / 6).rounded())))
        var sum = [0.0, 0, 0]
        for i in stride(from: (size - n) * size * 3, to: size * size * 3, by: 3) {
            sum[0] += pixels[i]; sum[1] += pixels[i + 1]; sum[2] += pixels[i + 2]
        }
        let count = Double(n * size)
        return sum.map { $0 / count }
    }

    public static func averageBands(_ bands: [[Double]]) -> [Double]? {
        guard !bands.isEmpty else { return nil }
        return (0..<3).map { i in bands.reduce(0) { $0 + $1[i] } / Double(bands.count) }
    }

    /// nil while a band is pending (the colour changes once), then the average of those read; all failed → fallback.
    public static func forBands(_ bands: [Band]) -> String? {
        var read: [[Double]] = []
        for b in bands {
            switch b {
            case .pending: return nil
            case .failed: continue
            case .read(let v): read.append(v)
            }
        }
        return from(averageBands(read))
    }

    /// WCAG contrast of white at `alpha` over `hex` (blended in sRGB, as iOS draws it).
    public static func whiteOverContrast(_ hex: String, alpha: Double) -> Double {
        let bg = rgb(hex)
        func mix(_ v: Double) -> Double { v + (255 - v) * alpha }
        let fg = luminance(RGB(r: mix(bg.r), g: mix(bg.g), b: mix(bg.b)))
        return (fg + 0.05) / (luminance(bg) + 0.05)
    }

    public static func from(_ rgb: [Double]?) -> String {
        guard let rgb, rgb.count == 3, rgb.allSatisfy(\.isFinite) else { return fallback }
        let base = RGB(r: clamp255(rgb[0]), g: clamp255(rgb[1]), b: clamp255(rgb[2]))
        if luminance(base) <= maxLuminance { return hex(base) }
        var lo = 0.0, hi = 1.0
        for _ in 0..<20 {
            let mid = (lo + hi) / 2
            if luminance(RGB(r: base.r * mid, g: base.g * mid, b: base.b * mid)) <= maxLuminance { lo = mid } else { hi = mid }
        }
        return hex(RGB(r: (base.r * lo).rounded(.down), g: (base.g * lo).rounded(.down), b: (base.b * lo).rounded(.down)))
    }

    public static func fromHex(_ hex: String) -> String {
        guard hex.count == 7, hex.first == "#", hex.dropFirst().allSatisfy(\.isHexDigit) else { return fallback }
        let c = rgb(hex)
        return from([c.r, c.g, c.b])
    }
}
