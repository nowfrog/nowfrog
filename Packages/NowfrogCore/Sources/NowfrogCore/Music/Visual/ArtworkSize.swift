import Foundation

/// YouTube Music artwork at the right resolution (SF `core/music/artwork.ts`). Google image URLs carry the size after
/// "=" (`=w120-h120-l90-rj`, `=s88-c-k-…`): only w, h and s are rewritten. i.ytimg.com URLs stay as they are. The
/// offline copy (`fileName`) is looked up by the app (M4).
public enum ArtworkSize {
    /// Sizes used across the app, so the image cache is reused.
    public static let buckets = [180, 360, 544, 1200]
    /// Now Playing and the lock screen.
    public static let large = 1200
    /// Extension of offline artwork files (SF ARTWORK_FILE_EXT).
    public static let fileExtension = ".jpg"

    nonisolated(unsafe) private static let google = try! NSRegularExpression(
        pattern: #"^(https://(?:lh[0-9]+\.googleusercontent\.com|yt[0-9]+\.ggpht\.com|yt[0-9]+\.googleusercontent\.com)/[^=?#]+)=([^?#]*)$"#)

    private static func match(_ url: String) -> (base: String, params: String)? {
        let ns = url as NSString
        guard let m = google.firstMatch(in: url, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    private static func isSizeParam(_ p: Substring) -> Bool {
        guard let first = p.first, "whs".contains(first) else { return false }
        let digits = p.dropFirst()
        return !digits.isEmpty && digits.allSatisfy { ("0"..."9").contains($0) }
    }

    /// Smallest bucket covering `px` (e.g. 3 × the points on screen), at most 1200.
    public static func bucket(_ px: Int) -> Int { buckets.first { $0 >= px } ?? buckets[buckets.count - 1] }

    /// The network URL at `px`.
    public static func remote(_ url: String, _ px: Int) -> String {
        guard let m = match(url) else { return url }
        var changed = false
        let params = m.params.split(separator: "-", omittingEmptySubsequences: false).map { p -> String in
            guard isSizeParam(p) else { return String(p) }
            changed = true
            return "\(p.first!)\(px)"
        }
        return changed ? "\(m.base)=\(params.joined(separator: "-"))" : url
    }

    /// `local(fileName)` returns the offline file URL when there is one (M4); otherwise the network URL.
    public static func atSize(_ url: String?, _ px: Int, local: ((String) -> String?)? = nil) -> String? {
        guard let url else { return nil }
        if let local, let file = local(fileName(url)) { return file }
        return remote(url, px)
    }

    /// The image independent of its size: Google URLs before "=", others whole.
    public static func key(_ url: String) -> String { match(url)?.base ?? url }

    private static func fnv1a(_ text: String, _ basis: UInt32) -> String {
        var h = basis
        for u in text.utf16 { h ^= UInt32(u); h = h &* 0x01000193 }
        let hex = String(h, radix: 16)
        return String(repeating: "0", count: max(0, 8 - hex.count)) + hex
    }

    /// Offline artwork file name (same for every size of an image).
    public static func fileName(_ url: String) -> String {
        let k = key(url)
        return fnv1a(k, 0x811c9dc5) + fnv1a(k, 0x050c5d1f) + ".jpg"
    }
}
