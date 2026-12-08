import NowfrogCore
import SwiftUI
import UIKit

/// Page colour of cover pages (SF `ArtworkPixels.swift` + `pageColorCache.ts`): the image drawn at 16×16, the bottom
/// band averaged, darkened by PageColor; 512 entries kept in memory.
@MainActor
enum ArtworkPixels {
    private static var bands: [String: [Double]] = [:]
    private static var order: [String] = []

    static func band(_ urlString: String) async -> [Double]? {
        if let hit = bands[urlString] { return hit }
        guard let url = URL(string: urlString),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let band = await Task.detached(priority: .utility, operation: { bottomBand(data) }).value else { return nil }
        bands[urlString] = band
        order.append(urlString)
        if order.count > 512 { bands[order.removeFirst()] = nil }
        return band
    }

    nonisolated static func bottomBand(_ data: Data) -> [Double]? {
        guard let image = UIImage(data: data)?.cgImage else { return nil }
        let size = 16
        var raw = [UInt8](repeating: 0, count: size * size * 4)
        guard let ctx = CGContext(data: &raw, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        var rgb: [Double] = []
        rgb.reserveCapacity(size * size * 3)
        for i in stride(from: 0, to: raw.count, by: 4) { rgb += [Double(raw[i]), Double(raw[i + 1]), Double(raw[i + 2])] }
        return PageColor.bottomBandColor(rgb, size: size)
    }

    /// Colour for the images of a cover (one image, or the two bottom tiles of a mosaic).
    static func pageColor(_ urls: [String]) async -> String {
        var read: [PageColor.Band] = []
        for u in urls { read.append((await band(u)).map { .read($0) } ?? .failed) }
        return PageColor.forBands(read) ?? PageColor.fallback
    }
}
