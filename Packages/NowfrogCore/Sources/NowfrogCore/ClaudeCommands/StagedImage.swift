import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// Photos Claude sends are untrusted bytes: a small file can claim a huge image (a decompression bomb). Every
/// photo a command applies is checked here before any section's pipeline sees it:
/// - its format and pixel size are read from the header (JPEG SOF, PNG IHDR, HEIC `ispe`), without decoding;
/// - anything that is not JPEG, PNG or HEIC, or above `maxPixels`, is refused;
/// - on Apple platforms ImageIO's own reading of the size is checked too, and the pipelines decode only through
///   `downsampled` (a `CGImageSource` thumbnail, never `UIImage(data:)`).
public enum StagedImage {
    /// About 100 MP: far above any phone camera (48 MP), far below what would exhaust memory when decoded.
    public static let maxPixels = 100_000_000

    public enum Format: String, Equatable, Sendable { case jpeg, png, heic }

    public struct Header: Equatable, Sendable {
        public var format: Format
        public var width: Int
        public var height: Int

        public init(format: Format, width: Int, height: Int) {
            self.format = format
            self.width = width
            self.height = height
        }

        /// Saturates instead of overflowing (a header can claim 4 billion × 4 billion).
        public var pixels: Int {
            let (p, overflow) = width.multipliedReportingOverflow(by: height)
            return overflow ? Int.max : p
        }
    }

    /// The format and pixel size the header declares; nil when it is not a JPEG, PNG or HEIC whose size can be read.
    public static func header(_ data: Data) -> Header? {
        let b = [UInt8](data)
        if let s = jpegSize(b) { return Header(format: .jpeg, width: s.0, height: s.1) }
        if let s = pngSize(b) { return Header(format: .png, width: s.0, height: s.1) }
        if let s = heicSize(b) { return Header(format: .heic, width: s.0, height: s.1) }
        return nil
    }

    /// Throws (a command failure with a short reason) unless the data is a JPEG, PNG or HEIC of at most `maxPixels`.
    @discardableResult
    public static func check(_ data: Data, maxPixels: Int = maxPixels) throws -> Header {
        guard let h = header(data) else { throw ClaudeCommandError.failed("the photo is not a JPEG, PNG or HEIC image nowfrog can read") }
        guard h.width > 0, h.height > 0, h.pixels <= maxPixels else {
            throw ClaudeCommandError.failed("the photo is too large (\(h.width)×\(h.height) pixels; at most \(maxPixels / 1_000_000) MP)")
        }
        #if canImport(ImageIO)
        if let size = imageIOSize(data), Double(size.0) * Double(size.1) > Double(maxPixels) {
            throw ClaudeCommandError.failed("the photo is too large (\(size.0)×\(size.1) pixels; at most \(maxPixels / 1_000_000) MP)")
        }
        #endif
        return h
    }

    // MARK: Headers

    private static func be16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 8 | Int(b[i + 1]) }
    private static func be32(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }

    /// The first frame header (SOF0…SOF15 but DHT, JPG, DAC) before the scan starts.
    static func jpegSize(_ b: [UInt8]) -> (Int, Int)? {
        guard b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = 2
        while i < b.count {
            guard b[i] == 0xFF else { return nil }
            while i < b.count, b[i] == 0xFF { i += 1 }
            guard i < b.count else { return nil }
            let m = b[i]
            i += 1
            if m == 0x01 || (0xD0...0xD8).contains(m) { continue }
            if m == 0xD9 || m == 0xDA { return nil }
            guard i + 1 < b.count else { return nil }
            let len = be16(b, i)
            guard len >= 2 else { return nil }
            if (0xC0...0xCF).contains(m), m != 0xC4, m != 0xC8, m != 0xCC {
                guard len >= 7, i + 6 < b.count else { return nil }
                return (be16(b, i + 5), be16(b, i + 3))
            }
            i += len
        }
        return nil
    }

    static func pngSize(_ b: [UInt8]) -> (Int, Int)? {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard b.count >= 24, Array(b[0..<8]) == signature, Array(b[12..<16]) == Array("IHDR".utf8) else { return nil }
        return (be32(b, 16), be32(b, 20))
    }

    private static let heicBrands: Set<String> = ["heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs"]

    /// A HEIC (by its `ftyp` brands, as the Worker checks them) and the largest `ispe` (image spatial extents) it
    /// declares: the full image of a grid is larger than its tiles and its thumbnail.
    static func heicSize(_ b: [UInt8]) -> (Int, Int)? {
        guard b.count >= 16, String(decoding: b[4..<8], as: UTF8.self) == "ftyp" else { return nil }
        let box = min(b.count, max(16, be32(b, 0)))
        let major = String(decoding: b[8..<12], as: UTF8.self)
        var compatible: [String] = []
        var j = 16
        while j + 4 <= box {
            compatible.append(String(decoding: b[j..<(j + 4)], as: UTF8.self))
            j += 4
        }
        guard heicBrands.contains(major) || (["mif1", "msf1"].contains(major) && compatible.contains(where: heicBrands.contains)) else { return nil }
        let ispe = Array("ispe".utf8)
        var best: (Int, Int)?
        var i = box
        while i + 16 <= b.count {
            if b[i] == ispe[0], b[i + 1] == ispe[1], b[i + 2] == ispe[2], b[i + 3] == ispe[3] {
                let s = (be32(b, i + 8), be32(b, i + 12))
                if best == nil || Double(s.0) * Double(s.1) > Double(best!.0) * Double(best!.1) { best = s }
                i += 16
            } else {
                i += 1
            }
        }
        return best
    }

    // MARK: Decoding (Apple platforms)

    #if canImport(ImageIO)
    /// The size ImageIO reads from the file's properties (no decoding).
    static func imageIOSize(_ data: Data) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    /// The image upright and at most `maxPixel` on its longer side, decoded by ImageIO's thumbnailer (which never
    /// holds the full-size bitmap); nil when the data fails `check` or cannot be read.
    public static func downsampled(_ data: Data, maxPixel: Int) -> CGImage? {
        guard (try? check(data)) != nil,
              let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    /// `downsampled`, encoded as JPEG.
    public static func jpeg(_ data: Data, maxPixel: Int, quality: Double) -> Data? {
        guard let image = downsampled(data, maxPixel: maxPixel) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
    #endif
}

extension ClaudeCommandHandlers {
    /// `withStagedFile` for a photo: the bytes reach `apply` only once `StagedImage.check` passed (JPEG, PNG or
    /// HEIC, at most about 100 MP by its header); a refused photo is deleted from the Worker like any other.
    static func withStagedImage<T: Sendable>(_ ref: StagedFileRef, _ ctx: ClaudeCommandContext,
                                             _ apply: (Data) async throws -> T) async throws -> T {
        try await withStagedFile(ref, ctx) { data in
            try StagedImage.check(data)
            return try await apply(data)
        }
    }
}
