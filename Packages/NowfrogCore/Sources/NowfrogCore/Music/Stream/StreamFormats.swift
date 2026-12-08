import Foundation

public enum StreamError: Error, Equatable, Sendable { case noAudioFormat }

/// A format as YouTube lists it (`RawFormat` in `SF/src/core/music/formats.ts`).
public struct RawFormat: Codable, Equatable, Sendable {
    public var itag: Int
    public var mimeType: String
    public var bitrate: Int
    public var url: String?
    /// Has signatureCipher: the url comes after deciphering the chosen format.
    public var ciphered: Bool
    public var contentLength: Int?
    public var hasVideo: Bool
    public var hasAudio: Bool
    public init(itag: Int, mimeType: String, bitrate: Int, url: String?, ciphered: Bool = false, contentLength: Int? = nil, hasVideo: Bool, hasAudio: Bool) {
        self.itag = itag; self.mimeType = mimeType; self.bitrate = bitrate; self.url = url; self.ciphered = ciphered
        self.contentLength = contentLength; self.hasVideo = hasVideo; self.hasAudio = hasAudio
    }
}

/// A playable audio URL. Never persisted.
public struct StreamInfo: Codable, Equatable, Sendable {
    public var url: String
    public var mimeType: String
    public var bitrate: Int
    public var itag: Int
    public var expiresAt: Date
    /// Bytes of the file when YouTube reports it (the downloader splits it into Range parts).
    public var contentLength: Int?
    public init(url: String, mimeType: String, bitrate: Int, itag: Int, expiresAt: Date, contentLength: Int? = nil) {
        self.url = url; self.mimeType = mimeType; self.bitrate = bitrate; self.itag = itag; self.expiresAt = expiresAt
        self.contentLength = contentLength
    }
}

public enum StreamFormats {
    static let preferredItag = 140
    static let fallbackTTL: TimeInterval = 5 * 3600

    /// itag 140 (AAC 128k) if present, else the highest-bitrate audio/mp4; only audio-only formats with a url or a cipher.
    public static func pick(_ formats: [RawFormat]) throws -> RawFormat {
        let c = formats.filter { $0.hasAudio && !$0.hasVideo && ($0.url != nil || $0.ciphered) && $0.mimeType.hasPrefix("audio/mp4") }
        if let p = c.first(where: { $0.itag == preferredItag }) { return p }
        guard let best = c.max(by: { $0.bitrate < $1.bitrate }) else { throw StreamError.noAudioFormat }
        return best
    }

    /// `expire` query parameter (unix seconds); otherwise now + 5 h.
    public static func expiry(of url: String, now: Date = Date()) -> Date {
        if let r = url.range(of: #"[?&]expire=(\d+)"#, options: .regularExpression),
           let secs = Double(url[r].split(separator: "=").last ?? "") {
            return Date(timeIntervalSince1970: secs)
        }
        return now.addingTimeInterval(fallbackTTL)
    }
}
