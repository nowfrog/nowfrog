import Foundation
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers
import UIKit
import PencilKit
import NowfrogCore

/// A render that could not be made (the original unreadable, the encoder refused it).
struct PhotoEditRenderError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Core Image renderer of a `PhotoEditRecipe`, in Apple's order: the lossless quarter turn, flip, straighten,
/// perspective, crop; then auto, the adjustment sliders, the filter; markup on top. Thread-safe (one shared CIContext);
/// every function may run off the main thread. CIImages never leave a function: callers get CGImages / UIImages / Data.
enum PhotoEditRenderer {
    /// Shared: a CIContext is thread-safe and expensive to make.
    nonisolated(unsafe) static let context = CIContext(options: [.cacheIntermediates: false])

    /// The longest side a full-resolution render may have.
    static let maxFullPixel: CGFloat = 12000
    /// The markup layer is drawn at most this large, then scaled up to the photo.
    private static let maxMarkupPixel: CGFloat = 5000

    // MARK: - Pipeline

    /// The recipe applied to `source` (decoded upright). The result's extent starts at (0, 0) and is integral.
    static func apply(_ recipe: PhotoEditRecipe, turn: Int, to source: CIImage) -> CIImage {
        var img = geometry(recipe, turn: turn, to: source)
        img = looks(recipe, img)
        if let m = recipe.markup, !m.isEmpty, let layer = markupLayer(m, size: img.extent.size) {
            img = layer.composited(over: img).cropped(to: img.extent)
        }
        return img
    }

    /// Steps (a)–(e): turn, flip, straighten, perspective, crop.
    static func geometry(_ recipe: PhotoEditRecipe, turn: Int, to source: CIImage) -> CIImage {
        var img = atOrigin(source)
        img = rotated(img, clockwise: PhotoEdit.normalized(turn))
        if recipe.flipH {
            let w = img.extent.width
            img = img.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
        }
        img = straightened(img, degrees: recipe.straighten)
        img = perspective(img, vertical: recipe.vertical, horizontal: recipe.horizontal)
        if let c = recipe.crop, !c.isFull { img = cropped(img, c.clamped) }
        return img
    }

    /// Steps (f)–(h): auto, adjustments, filter.
    static func looks(_ recipe: PhotoEditRecipe, _ input: CIImage) -> CIImage {
        let rect = input.extent
        var img = input
        if recipe.auto { img = autoAdjusted(img) }
        img = adjusted(img, recipe, rect: rect)
        if let f = recipe.filter, recipe.filterAmount > 0.001 {
            let filtered = preset(f, img, rect: rect)
            let amount = min(max(recipe.filterAmount, 0), 1)
            img = amount >= 0.999 ? filtered
                : img.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": filtered, "inputTime": amount])
        }
        return img.cropped(to: rect)
    }

    // MARK: Geometry

    private static func atOrigin(_ img: CIImage) -> CIImage {
        let e = img.extent
        guard !e.isInfinite, e.origin != .zero else { return img }
        return img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }

    /// Exact quarter turns (Core Image is y-up, so a clockwise turn is a negative angle).
    private static func rotated(_ img: CIImage, clockwise turn: Int) -> CIImage {
        let w = img.extent.width, h = img.extent.height
        switch turn {
        case 90: return img.transformed(by: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w))
        case 180: return img.transformed(by: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h))
        case 270: return img.transformed(by: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0))
        default: return img
        }
    }

    /// Turned by `degrees` (positive = clockwise) about the centre, then cropped to the largest rectangle of the same
    /// aspect inside the turned photo (no empty corners).
    private static func straightened(_ img: CIImage, degrees: Double) -> CIImage {
        guard abs(degrees) > 0.001 else { return img }
        let w = img.extent.width, h = img.extent.height
        let a = abs(degrees) * .pi / 180
        let s = straightenScale(width: w, height: h, radians: a)
        let cx = w / 2, cy = h / 2
        let turn = CGAffineTransform(translationX: cx, y: cy)
            .rotated(by: -CGFloat(degrees) * .pi / 180)
            .translatedBy(x: -cx, y: -cy)
        let iw = max(1, floor(w * s)), ih = max(1, floor(h * s))
        let inner = CGRect(x: (cx - iw / 2).rounded(), y: (cy - ih / 2).rounded(), width: iw, height: ih)
        return atOrigin(img.clampedToExtent().transformed(by: turn).cropped(to: inner))
    }

    /// The zoom (≤ 1) of a `width` × `height` rectangle that fits inside the same rectangle turned by `radians`.
    static func straightenScale(width w: CGFloat, height h: CGFloat, radians a: Double) -> CGFloat {
        let c = CGFloat(cos(a)), s = CGFloat(sin(a))
        guard w > 0, h > 0 else { return 1 }
        return min(w / (w * c + h * s), h / (w * s + h * c), 1)
    }

    /// Keystone: Vertical > 0 widens the top edge (straightens lines converging upwards), < 0 the bottom one;
    /// Horizontal > 0 makes the right edge taller, < 0 the left one. Corners only move outwards, so the original
    /// rectangle stays covered and is the clean result.
    private static func perspective(_ img: CIImage, vertical v: Double, horizontal hz: Double) -> CIImage {
        guard abs(v) > 0.001 || abs(hz) > 0.001 else { return img }
        let w = img.extent.width, h = img.extent.height
        let k: CGFloat = 0.3
        let dTop = v > 0 ? CGFloat(v) * k * w : 0
        let dBottom = v < 0 ? CGFloat(-v) * k * w : 0
        let eRight = hz > 0 ? CGFloat(hz) * k * h : 0
        let eLeft = hz < 0 ? CGFloat(-hz) * k * h : 0
        let out = img.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(x: -dTop, y: h + eLeft),
            "inputTopRight": CIVector(x: w + dTop, y: h + eRight),
            "inputBottomRight": CIVector(x: w + dBottom, y: -eRight),
            "inputBottomLeft": CIVector(x: -dBottom, y: -eLeft),
        ])
        // One pixel in on every side: the quad's edges touch the rectangle and are antialiased there.
        let inner = CGRect(x: 1, y: 1, width: max(1, w - 2), height: max(1, h - 2))
        return atOrigin(out.cropped(to: inner))
    }

    /// `c` is in fractions, origin top-left; Core Image is y-up.
    private static func cropped(_ img: CIImage, _ c: PhotoEditRect) -> CIImage {
        let w = img.extent.width, h = img.extent.height
        let x = (CGFloat(c.x) * w).rounded()
        let cw = max(1, (CGFloat(c.w) * w).rounded())
        let ch = max(1, (CGFloat(c.h) * h).rounded())
        let y = (h - CGFloat(c.y) * h - ch).rounded()
        let r = CGRect(x: min(max(x, 0), w - 1), y: min(max(y, 0), h - 1), width: cw, height: ch).intersection(img.extent)
        guard !r.isNull, r.width >= 1, r.height >= 1 else { return img }
        return atOrigin(img.cropped(to: r))
    }

    // MARK: Light and colour

    /// Apple's Auto: analysed on a small copy (fast, and the same at every resolution), applied to the image.
    private static func autoAdjusted(_ img: CIImage) -> CIImage {
        let e = img.extent
        let long = max(e.width, e.height)
        guard long >= 1 else { return img }
        let probe = long > 640 ? img.transformed(by: CGAffineTransform(scaleX: 640 / long, y: 640 / long)) : img
        let filters = probe.autoAdjustmentFilters(options: [.redEye: false, .features: [CIFeature]()])
        var out = img
        for f in filters {
            f.setValue(out, forKey: kCIInputImageKey)
            if let o = f.outputImage { out = o }
        }
        return out.cropped(to: e)
    }

    /// A filter that reads neighbouring pixels: edges clamped, result cropped back.
    private static func local(_ img: CIImage, _ rect: CGRect, _ name: String, _ params: [String: Any]) -> CIImage {
        img.clampedToExtent().applyingFilter(name, parameters: params).cropped(to: rect)
    }

    /// Kelvin of the assumed light for a warmth of −1…1 (symmetric in mireds around 6500 K): above 6500 warms.
    private static func temperature(_ img: CIImage, warmth: Double, tint: Double) -> CIImage {
        guard abs(warmth) > 0.0005 || abs(tint) > 0.0005 else { return img }
        let kelvin = 1_000_000 / (1_000_000 / 6500 - warmth * 55)
        return img.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: CGFloat(kelvin), y: CGFloat(tint * 100)),
            "inputTargetNeutral": CIVector(x: 6500, y: 0),
        ])
    }

    private static func colorControls(_ img: CIImage, saturation: Double = 1, brightness: Double = 0, contrast: Double = 1) -> CIImage {
        img.applyingFilter("CIColorControls", parameters: [
            "inputSaturation": saturation, "inputBrightness": brightness, "inputContrast": contrast,
        ])
    }

    private static func adjusted(_ input: CIImage, _ r: PhotoEditRecipe, rect: CGRect) -> CIImage {
        var img = input
        let long = max(rect.width, rect.height)
        func v(_ a: PhotoAdjustment) -> Double { r.value(a) }

        let exposure = v(.exposure)
        if exposure != 0 { img = img.applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure * 2]) }

        // Brilliance: lift the shadows, hold the highlights, a touch of local contrast.
        let brilliance = v(.brilliance)
        if brilliance != 0 {
            img = local(img, rect, "CIHighlightShadowAdjust", [
                "inputShadowAmount": brilliance * 0.55,
                "inputHighlightAmount": 1 - max(0, brilliance) * 0.35,
            ])
            img = local(img, rect, "CIUnsharpMask", ["inputRadius": long * 0.01, "inputIntensity": abs(brilliance) * 0.25])
            img = colorControls(img, brightness: brilliance < 0 ? brilliance * 0.03 : 0, contrast: 1 + brilliance * 0.05)
        }

        // Highlights (down: recover; up: a curve) and shadows share one filter.
        let highlights = v(.highlights), shadows = v(.shadows)
        if highlights < 0 || shadows != 0 {
            img = local(img, rect, "CIHighlightShadowAdjust", [
                "inputHighlightAmount": 1 + min(0, highlights) * 0.8,
                "inputShadowAmount": shadows,
            ])
        }

        let contrast = v(.contrast), saturation = v(.saturation)
        if contrast != 0 || saturation != 0 {
            img = colorControls(img, saturation: 1 + saturation, contrast: 1 + contrast * 0.5)
        }

        // Brightness (mid-tones) and highlights up: one tone curve.
        let brightness = v(.brightness)
        let up = max(0, highlights)
        if brightness != 0 || up != 0 {
            let ys: [Double] = [
                0,
                0.25 + brightness * 0.10,
                0.5 + brightness * 0.13 + up * 0.02,
                0.75 + brightness * 0.09 + up * 0.08,
                1 + min(0, brightness) * 0.04,
            ]
            var last = -1.0
            var points: [CIVector] = []
            for (i, y) in ys.enumerated() {
                let c = max(min(y, 1), last + 0.001)
                last = c
                points.append(CIVector(x: CGFloat(i) * 0.25, y: CGFloat(min(c, 1))))
            }
            img = img.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": points[0], "inputPoint1": points[1], "inputPoint2": points[2],
                "inputPoint3": points[3], "inputPoint4": points[4],
            ])
        }

        // Black point (> 0 crushes the blacks, < 0 lifts them), in the linear working space.
        let black = v(.blackPoint)
        if black != 0 {
            let scale: CGFloat, bias: CGFloat
            if black > 0 {
                let p = CGFloat(black) * 0.035
                scale = 1 / (1 - p)
                bias = -p / (1 - p)
            } else {
                let q = CGFloat(-black) * 0.025
                scale = 1 - q
                bias = q
            }
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
            ]).applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
        }

        let vibrance = v(.vibrance)
        if vibrance != 0 { img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": vibrance]) }

        img = temperature(img, warmth: v(.warmth), tint: v(.tint))

        let noise = v(.noiseReduction)
        if noise > 0 {
            img = local(img, rect, "CINoiseReduction", ["inputNoiseLevel": 0.01 + noise * 0.05, "inputSharpness": 0.4])
        }

        let sharpness = v(.sharpness)
        if sharpness > 0 { img = local(img, rect, "CISharpenLuminance", ["inputSharpness": sharpness * 1.2]) }

        let definition = v(.definition)
        if definition > 0 {
            img = local(img, rect, "CIUnsharpMask", ["inputRadius": long * 0.012, "inputIntensity": definition * 0.6])
        }

        // Vignette: < 0 lightens the edges.
        let vignette = v(.vignette)
        if vignette != 0 {
            img = img.applyingFilter("CIVignetteEffect", parameters: [
                "inputCenter": CIVector(x: rect.midX, y: rect.midY),
                "inputRadius": hypot(rect.width, rect.height) * 0.42,
                "inputIntensity": vignette,
                "inputFalloff": 0.6,
            ])
        }
        return img.cropped(to: rect)
    }

    /// Approximations of Apple's filters.
    private static func preset(_ p: PhotoFilterPreset, _ input: CIImage, rect: CGRect) -> CIImage {
        let long = max(rect.width, rect.height)
        func vivid(_ img: CIImage) -> CIImage {
            colorControls(img, saturation: 1.28, contrast: 1.08).applyingFilter("CIVibrance", parameters: ["inputAmount": 0.15])
        }
        func dramatic(_ img: CIImage) -> CIImage {
            var out = local(img, rect, "CIHighlightShadowAdjust", ["inputHighlightAmount": 0.7, "inputShadowAmount": 0.2])
            out = local(out, rect, "CIUnsharpMask", ["inputRadius": long * 0.015, "inputIntensity": 0.7])
            return colorControls(out, saturation: 0.72, brightness: -0.03, contrast: 1.1)
        }
        let out: CIImage
        switch p {
        case .vivid: out = vivid(input)
        case .vividWarm: out = temperature(vivid(input), warmth: 0.4, tint: 0)
        case .vividCool: out = temperature(vivid(input), warmth: -0.4, tint: 0)
        case .dramatic: out = dramatic(input)
        case .dramaticWarm: out = temperature(dramatic(input), warmth: 0.45, tint: 0)
        case .dramaticCool: out = temperature(dramatic(input), warmth: -0.45, tint: 0)
        case .mono: out = input.applyingFilter("CIPhotoEffectMono", parameters: [:])
        case .silvertone:
            out = colorControls(input.applyingFilter("CIPhotoEffectTonal", parameters: [:]), brightness: 0.02, contrast: 1.12)
        case .noir: out = input.applyingFilter("CIPhotoEffectNoir", parameters: [:])
        }
        return out.cropped(to: rect)
    }

    // MARK: Markup

    /// The markup drawn on a transparent layer the size of the edited photo (at most `maxMarkupPixel`, scaled up).
    private static func markupLayer(_ m: PhotoMarkup, size: CGSize) -> CIImage? {
        guard size.width >= 1, size.height >= 1 else { return nil }
        let k = min(1, maxMarkupPixel / max(size.width, size.height))
        let w = max(1, Int((size.width * k).rounded())), h = max(1, Int((size.height * k).rounded()))
        guard let cg = markupImage(m, width: w, height: h) else { return nil }
        var layer = CIImage(cgImage: cg)
        if w != Int(size.width) || h != Int(size.height) {
            layer = layer.transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(w), y: size.height / CGFloat(h)))
        }
        return layer
    }

    /// The drawing and the text labels in a `width` × `height` transparent bitmap (nil when nothing was drawn).
    static func markupImage(_ m: PhotoMarkup, width w: Int, height h: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.clear(full)
        ctx.interpolationQuality = .high
        var drew = false
        if let b64 = m.drawing, !b64.isEmpty, m.canvasW > 0, m.canvasH > 0, let data = Data(base64Encoded: b64),
           let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty {
            let canvas = CGRect(x: 0, y: 0, width: m.canvasW, height: m.canvasH)
            let ui = drawing.image(from: canvas, scale: CGFloat(w) / CGFloat(m.canvasW))
            if let cg = ui.cgImage {
                ctx.draw(cg, in: full)
                drew = true
            }
        }
        let shorter = CGFloat(min(w, h))
        for t in m.texts {
            let text = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            drawText(text, in: ctx, centre: CGPoint(x: CGFloat(t.x) * CGFloat(w), y: (1 - CGFloat(t.y)) * CGFloat(h)),
                     fontSize: max(2, CGFloat(t.size) * shorter), color: t.color)
            drew = true
        }
        return drew ? ctx.makeImage() : nil
    }

    /// Centred lines of bold system text (the editor shows `.system(size:weight: .bold)`), y-up context.
    private static func drawText(_ text: String, in ctx: CGContext, centre: CGPoint, fontSize: CGFloat, color: String) {
        let c = rgba(color)
        let cgColor = CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor,
        ]
        let lines = text.components(separatedBy: .newlines).map {
            CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: attrs))
        }
        let ascent = font.ascender, descent = -font.descender
        let lineHeight = font.lineHeight
        let total = lineHeight * CGFloat(lines.count)
        ctx.saveGState()
        ctx.textMatrix = .identity
        var baseline = centre.y + total / 2 - ascent - (lineHeight - ascent - descent) / 2
        for line in lines {
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            ctx.textPosition = CGPoint(x: centre.x - width / 2, y: baseline)
            CTLineDraw(line, ctx)
            baseline -= lineHeight
        }
        ctx.restoreGState()
    }

    /// "#RRGGBB" or "#RRGGBBAA" → components 0…1 (white when unreadable).
    static func rgba(_ hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let n = UInt64(s, radix: 16) else { return (1, 1, 1, 1) }
        let v = s.count == 6 ? (n << 8) | 0xFF : n
        return (CGFloat((v >> 24) & 0xFF) / 255, CGFloat((v >> 16) & 0xFF) / 255,
                CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
    }

    // MARK: - Rendering

    /// The recipe applied to an upright CGImage; the long side at most `maxPixel` when given.
    static func render(_ recipe: PhotoEditRecipe, turn: Int, image: CGImage, maxPixel: CGFloat?) -> CGImage? {
        autoreleasepool { () -> CGImage? in
            var out = apply(recipe, turn: turn, to: CIImage(cgImage: image))
            if let maxPixel { out = fitted(out, maxPixel: maxPixel) }
            let e = out.extent
            guard !e.isInfinite, e.width >= 1, e.height >= 1 else { return nil }
            return context.createCGImage(out, from: e, format: .RGBA8, colorSpace: outputSpace(image.colorSpace))
        }
    }

    /// Scaled down (never up) so the long side is at most `maxPixel`; extent integral at (0, 0).
    static func fitted(_ img: CIImage, maxPixel: CGFloat) -> CIImage {
        let e = img.extent
        let long = max(e.width, e.height)
        guard long > maxPixel, maxPixel >= 1 else { return img }
        let s = maxPixel / long
        let w = max(1, floor(e.width * s)), h = max(1, floor(e.height * s))
        return img.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: s, y: s), highQualityDownsample: true)
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// The file's own RGB space (Display P3…), else sRGB (grey/CMYK files, HDR transfer functions, linear spaces).
    static func outputSpace(_ cs: CGColorSpace?) -> CGColorSpace {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cs, cs.model == .rgb else { return srgb }
        if let name = cs.name {
            let n = (name as String).lowercased()
            if n.contains("2100") || n.contains("pq") || n.contains("hlg") || n.contains("linear") || n.contains("extended") {
                return CGColorSpace(name: CGColorSpace.displayP3) ?? srgb
            }
        }
        return cs
    }

    /// A preview of the file decoded small (ImageIO thumbnail, EXIF orientation applied) and edited.
    static func preview(url: URL, recipe: PhotoEditRecipe, turn: Int, maxPixel: CGFloat) -> UIImage? {
        // Decode larger when a crop keeps only part of the photo, so the preview stays sharp.
        let keep = recipe.crop.flatMap { $0.isFull ? nil : max($0.clamped.w, $0.clamped.h) } ?? 1
        let decode = min(maxPixel / max(CGFloat(keep), 0.34), maxPixel * 3)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: decode,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let out = render(recipe, turn: turn, image: cg, maxPixel: maxPixel) else { return nil }
        return UIImage(cgImage: out)
    }

    /// Small previews of every filter (plus the image itself first, `nil` = Original) over `base`.
    static func filterThumbnails(_ base: CGImage) -> [(PhotoFilterPreset?, CGImage)] {
        var out: [(PhotoFilterPreset?, CGImage)] = [(nil, base)]
        for p in PhotoFilterPreset.allCases {
            var r = PhotoEditRecipe()
            r.filter = p
            r.filterAmount = 1
            if let cg = render(r, turn: 0, image: base, maxPixel: nil) { out.append((p, cg)) }
        }
        return out
    }

    // MARK: - Full-resolution JPEG

    /// The edited photo at full resolution (long side ≤ 12000 px) as a JPEG (quality 0.95) carrying the original's
    /// metadata: orientation 1 (the pixels are upright), new pixel size, and the edit's date and location when set.
    static func jpeg(originalURL: URL, edit: PhotoEdit, turn: Int) throws -> Data {
        try autoreleasepool { () throws -> Data in
            guard let src = CGImageSourceCreateWithURL(originalURL as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(src) > 0 else {
                throw PhotoEditRenderError(message: "The original photo could not be opened.")
            }
            let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]) ?? [:]
            let decodeOpts: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: false, kCGImageSourceShouldCache: false]
            guard let cg = CGImageSourceCreateImageAtIndex(src, 0, decodeOpts as CFDictionary) else {
                throw PhotoEditRenderError(message: "The original photo could not be decoded.")
            }
            let exif = (props[kCGImagePropertyOrientation as String] as? NSNumber)?.uint32Value ?? 1
            let orientation = CGImagePropertyOrientation(rawValue: exif) ?? .up
            var out = apply(edit.recipe, turn: turn, to: CIImage(cgImage: cg).oriented(orientation))
            out = fitted(out, maxPixel: maxFullPixel)
            let e = out.extent
            guard !e.isInfinite, e.width >= 1, e.height >= 1,
                  let rendered = context.createCGImage(out, from: e, format: .RGBA8, colorSpace: outputSpace(cg.colorSpace)) else {
                throw PhotoEditRenderError(message: "The edited photo could not be rendered.")
            }
            let meta = metadata(props, width: rendered.width, height: rendered.height, edit: edit)
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw PhotoEditRenderError(message: "The JPEG encoder is not available.")
            }
            CGImageDestinationAddImage(dest, rendered, meta as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw PhotoEditRenderError(message: "The edited photo could not be saved as JPEG.")
            }
            return data as Data
        }
    }

    /// The original's properties for the render: upright, its new size, edited date and location.
    private static func metadata(_ props: [String: Any], width: Int, height: Int, edit: PhotoEdit) -> [String: Any] {
        var meta = props
        for key in [kCGImagePropertyFileSize, kCGImagePropertyPNGDictionary, kCGImagePropertyMakerAppleDictionary,
                    kCGImagePropertyProfileName, kCGImagePropertyDepth, kCGImagePropertyHasAlpha] {
            meta.removeValue(forKey: key as String)
        }
        meta.removeValue(forKey: "{HEIF}")
        meta[kCGImagePropertyOrientation as String] = 1
        meta[kCGImagePropertyPixelWidth as String] = width
        meta[kCGImagePropertyPixelHeight as String] = height

        var tiff = (meta[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        var exif = (meta[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = width
        exif[kCGImagePropertyExifPixelYDimension as String] = height

        if let d = edit.date, PhotoEdit.isValidDate(d) {
            // "YYYY-MM-DDTHH:MM:SS" → EXIF "YYYY:MM:DD HH:MM:SS".
            let s = d.replacingOccurrences(of: "-", with: ":").replacingOccurrences(of: "T", with: " ")
            exif[kCGImagePropertyExifDateTimeOriginal as String] = s
            exif[kCGImagePropertyExifDateTimeDigitized as String] = s
            tiff[kCGImagePropertyTIFFDateTime as String] = s
        }
        meta[kCGImagePropertyTIFFDictionary as String] = tiff
        meta[kCGImagePropertyExifDictionary as String] = exif

        if let loc = edit.location, loc.isValid {
            meta[kCGImagePropertyGPSDictionary as String] = [
                kCGImagePropertyGPSLatitude as String: abs(loc.lat),
                kCGImagePropertyGPSLatitudeRef as String: loc.lat >= 0 ? "N" : "S",
                kCGImagePropertyGPSLongitude as String: abs(loc.lon),
                kCGImagePropertyGPSLongitudeRef as String: loc.lon >= 0 ? "E" : "W",
            ] as [String: Any]
        }
        meta[kCGImageDestinationLossyCompressionQuality as String] = 0.95
        return meta
    }
}
