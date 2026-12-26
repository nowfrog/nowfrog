import SwiftUI
import Vision
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import NowfrogCore

/// A photo ready to be saved with an item, and the colours guessed from it.
struct PreparedWardrobePhoto: Sendable {
    let photo: WardrobePhoto
    let colors: [String]
}

/// New Item's photo pipeline for the photos Claude sends (`wardrobe.item_create` / `wardrobe.item_photo`): the same
/// downscale, on-device subject lifting and colour guess as a photo picked by hand. Nothing leaves the phone.
struct WardrobeCommandPhotos: WardrobePhotoPreparing {
    func prepare(_ data: Data) async -> WardrobePreparedPhoto? {
        guard let p = await WardrobeImaging.prepare(data) else { return nil }
        return WardrobePreparedPhoto(photo: p.photo, colors: p.colors)
    }
}

/// Photo work for the Wardrobe, all off the main thread: downscale, lift the subject (Vision), guess colours,
/// load thumbnails, draw a look's preview.
enum WardrobeImaging {
    static let originalMaxPixel = 2048
    static let cutoutMaxPixel = 1400

    /// Downscaled JPEG of the photo as taken, plus the cut-out subject as a PNG when Vision finds one.
    nonisolated static func prepare(_ data: Data) async -> PreparedWardrobePhoto? {
        await Task.detached(priority: .userInitiated) { process(data) }.value
    }

    nonisolated static func process(_ data: Data) -> PreparedWardrobePhoto? {
        guard let cg = downsample(data, maxPixel: originalMaxPixel), let jpeg = encode(cg, type: .jpeg, quality: 0.85) else {
            return nil
        }
        var cutoutData: Data?
        var colors: [String] = []
        if let lifted = liftSubject(cg) {
            let small = scaled(lifted, maxPixel: cutoutMaxPixel)
            cutoutData = encode(small, type: .png, quality: 1)
            colors = WardrobePalette.dominant(samplePixels(small))
        }
        if colors.isEmpty {
            // No subject found: the middle of the photo is the best guess.
            let w = cg.width, h = cg.height
            if let middle = cg.cropping(to: CGRect(x: w / 4, y: h / 4, width: max(w / 2, 1), height: max(h / 2, 1))) {
                colors = WardrobePalette.dominant(samplePixels(middle))
            }
        }
        return PreparedWardrobePhoto(photo: WardrobePhoto(original: jpeg, cutout: cutoutData), colors: colors)
    }

    /// The image upright and at most `maxPixel` on its longer side.
    nonisolated static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    nonisolated private static func thumbnail(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Vision subject lifting: every foreground instance, cropped to their extent, on a transparent background.
    nonisolated static func liftSubject(_ image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first, !observation.allInstances.isEmpty else { return nil }
            let buffer = try observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                             croppedToInstancesExtent: true)
            let ci = CIImage(cvPixelBuffer: buffer)
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            return CIContext().createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: space)
        } catch {
            return nil
        }
    }

    nonisolated static func scaled(_ image: CGImage, maxPixel: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxPixel else { return image }
        let factor = Double(maxPixel) / Double(longest)
        let w = max(Int(Double(image.width) * factor), 1), h = max(Int(Double(image.height) * factor), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    nonisolated static func encode(_ image: CGImage, type: UTType, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// The image drawn at 24×24, as straight (not premultiplied) pixels.
    nonisolated static func samplePixels(_ image: CGImage) -> [WardrobePixel] {
        let side = 24
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        var out: [WardrobePixel] = []
        out.reserveCapacity(side * side)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let a = bytes[i + 3]
            func straight(_ v: UInt8) -> UInt8 { a == 0 ? 0 : UInt8(min(255, Int(v) * 255 / Int(a))) }
            out.append(WardrobePixel(r: straight(bytes[i]), g: straight(bytes[i + 1]), b: straight(bytes[i + 2]), a: a))
        }
        return out
    }

    /// A downsampled picture from a file, decoded off the main thread.
    nonisolated static func load(_ url: URL, maxPixel: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = thumbnail(source, maxPixel: maxPixel) else {
                return nil
            }
            return UIImage(cgImage: cg)
        }.value
    }

    /// A look drawn as a square PNG (for the file next to the look's JSON, seen in Files).
    nonisolated static func renderLook(_ pieces: [LookPiece], photos: [UUID: URL], side: CGFloat = 900) async -> Data? {
        await Task.detached(priority: .utility) {
            var images: [UUID: CGImage] = [:]
            for p in pieces {
                guard let url = photos[p.itemId], let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = thumbnail(source, maxPixel: 900) else { continue }
                images[p.itemId] = cg
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            let image = renderer.image { _ in
                for p in pieces.sorted(by: { $0.z < $1.z }) {
                    guard let cg = images[p.itemId] else { continue }
                    let rect = LookGeometry.rect(for: p, imageSize: CGSize(width: cg.width, height: cg.height), side: side)
                    UIImage(cgImage: cg).draw(in: rect)
                }
            }
            return image.pngData()
        }.value
    }
}

/// Where a piece sits on a canvas of `side` points: the picture fitted in a square of `scale × side` centred on
/// the piece (as `LookCanvasView` draws it).
enum LookGeometry {
    nonisolated static func rect(for p: LookPiece, imageSize: CGSize, side: CGFloat) -> CGRect {
        let box = CGFloat(p.scale) * side
        let ratio = imageSize.width > 0 ? imageSize.height / imageSize.width : 1
        let w = ratio > 1 ? box / ratio : box
        let h = ratio > 1 ? box : box * ratio
        return CGRect(x: CGFloat(p.x) * side - w / 2, y: CGFloat(p.y) * side - h / 2, width: w, height: h)
    }
}

/// Thumbnails kept in memory while the app runs.
@MainActor
final class WardrobeImageCache {
    static let shared = WardrobeImageCache()
    private let memory = NSCache<NSString, UIImage>()

    init() {
        memory.countLimit = 400
    }

    func image(_ url: URL, maxPixel: Int) -> UIImage? {
        memory.object(forKey: key(url, maxPixel))
    }

    func load(_ url: URL, maxPixel: Int) async -> UIImage? {
        if let hit = image(url, maxPixel: maxPixel) { return hit }
        guard let loaded = await WardrobeImaging.load(url, maxPixel: maxPixel) else { return nil }
        memory.setObject(loaded, forKey: key(url, maxPixel))
        return loaded
    }

    /// After a photo is replaced (same file name, new content).
    func clear() {
        memory.removeAllObjects()
    }

    private func key(_ url: URL, _ maxPixel: Int) -> NSString { "\(url.path)#\(maxPixel)" as NSString }
}
