import CoreGraphics
import NowfrogCore
import Foundation
import ImageIO

/// Reduced artwork pixels (vendored from Spotifrog `ArtworkPixels.swift`): loads http(s)/file artwork (8 s max),
/// ImageIO thumbnail with EXIF orientation, centre square, drawn at size × size over opaque black in sRGB →
/// `[r, g, b, …]`; nil on any error. Feeds the aurora palette and the cover page colour.
enum ArtworkPixels {
  /// Secondi massimi per scaricare la copertina.
  private static let timeout: TimeInterval = 8
  /// Lato massimo accettato (16 e' quello usato dall'app).
  private static let maxSize = 64

  nonisolated static func load(_ urlString: String, size: Int) async -> [Int]? {
    guard size >= 1, size <= maxSize, let url = url(from: urlString) else {
      return nil
    }
    guard let data = await data(from: url), !Task.isCancelled else {
      return nil
    }
    return pixels(of: data, size: size)
  }

  nonisolated private static func url(from string: String) -> URL? {
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("/") {
      return URL(fileURLWithPath: trimmed)
    }
    guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
      return nil
    }
    return ["http", "https", "file"].contains(scheme) ? url : nil
  }

  nonisolated private static func data(from url: URL) async -> Data? {
    if url.isFileURL {
      return try? Data(contentsOf: url, options: .mappedIfSafe)
    }
    let seconds = timeout
    let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: seconds)
    // Il timeout della richiesta conta solo l'inattivita': la gara con un'attesa limita il tempo totale.
    return await withTaskGroup(of: Data?.self, returning: Data?.self) { group in
      group.addTask {
        guard let result = try? await URLSession.shared.data(for: request) else {
          return nil
        }
        let (body, response) = result
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
          return nil
        }
        return body
      }
      group.addTask {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return nil
      }
      let first: Data?? = await group.next()
      group.cancelAll()
      return first ?? nil
    }
  }

  nonisolated private static func pixels(of data: Data, size: Int) -> [Int]? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
      return nil
    }
    // Miniatura gia' piccola (con l'orientamento EXIF applicato): ridurre a 16x16 un'immagine intera costa di piu'.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: max(size * 8, 128),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let square = centerSquare(of: image)
    else {
      return nil
    }

    let bytesPerRow = size * 4
    var buffer = [UInt8](repeating: 0, count: bytesPerRow * size)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let drawn: Bool = buffer.withUnsafeMutableBytes { raw -> Bool in
      guard
        let context = CGContext(
          data: raw.baseAddress,
          width: size,
          height: size,
          bitsPerComponent: 8,
          bytesPerRow: bytesPerRow,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else {
        return false
      }
      let rect = CGRect(x: 0, y: 0, width: size, height: size)
      // Fondo nero opaco: le parti trasparenti contano come scure e i byte non restano premoltiplicati.
      context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
      context.fill(rect)
      context.interpolationQuality = .high
      context.draw(square, in: rect)
      return true
    }
    guard drawn else {
      return nil
    }

    // Memoria RGBA (ordine dei byte predefinito), prima riga = in alto. Si tiene solo RGB.
    var rgb: [Int] = []
    rgb.reserveCapacity(size * size * 3)
    for index in stride(from: 0, to: buffer.count, by: 4) {
      rgb.append(Int(buffer[index]))
      rgb.append(Int(buffer[index + 1]))
      rgb.append(Int(buffer[index + 2]))
    }
    return rgb
  }

  /// Il quadrato centrale dell'immagine (l'immagine stessa se e' gia' quadrata).
  nonisolated private static func centerSquare(of image: CGImage) -> CGImage? {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0 else {
      return nil
    }
    if width == height {
      return image
    }
    let side = min(width, height)
    let rect = CGRect(x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)
    return image.cropping(to: rect)
  }
}

/// Cover page colour (SF `pageColorCache.ts`): 16×16 pixels, bottom band averaged, darkened by PageColor; 512 kept.
@MainActor
enum PageColorCache {
    private static var bands: [String: [Double]] = [:]
    private static var order: [String] = []

    static func band(_ url: String) async -> [Double]? {
        if let hit = bands[url] { return hit }
        guard let px = await ArtworkPixels.load(url, size: 16), let band = PageColor.bottomBandColor(px.map(Double.init), size: 16) else { return nil }
        bands[url] = band
        order.append(url)
        if order.count > 512 { bands[order.removeFirst()] = nil }
        return band
    }

    /// Colour for the images of a cover (one image, or the two bottom tiles of a mosaic).
    static func pageColor(_ urls: [String]) async -> String {
        var read: [PageColor.Band] = []
        for u in urls { read.append((await band(u)).map { .read($0) } ?? .failed) }
        return PageColor.forBands(read) ?? PageColor.fallback
    }
}
