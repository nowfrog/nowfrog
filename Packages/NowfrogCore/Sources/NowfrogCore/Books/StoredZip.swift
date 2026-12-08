import Foundation

/// Minimal ZIP: writes uncompressed ("stored") archives like JSZip's default, reads stored entries and hands
/// deflated ones to `inflate` (the app passes Apple's raw-deflate decompressor; Foundation alone has none).
public enum StoredZip {
    public struct Entry: Equatable, Sendable {
        public let name: String
        public let data: Data

        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    public enum ZipError: Error, Equatable, LocalizedError {
        case notAZip
        case unsupported(String)
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .notAZip: return "This file is not a ZIP archive."
            case .unsupported(let why): return "Unsupported ZIP: \(why)."
            case .damaged(let name): return "The ZIP is damaged (\(name))."
            }
        }
    }

    /// (compressed bytes, uncompressed size) → bytes
    public typealias Inflate = @Sendable (Data, Int) throws -> Data

    public static func write(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        for e in entries {
            let name = Data(e.name.utf8)
            let crc = crc32(e.data)
            let offset = UInt32(out.count)
            out.append(le32(0x04034B50))
            out.append(le16(20)); out.append(le16(0x0800)); out.append(le16(0))   // version, UTF-8 names, stored
            out.append(le16(0)); out.append(le16(0x21))                           // time, date (1980-01-01)
            out.append(le32(crc)); out.append(le32(UInt32(e.data.count))); out.append(le32(UInt32(e.data.count)))
            out.append(le16(UInt16(name.count))); out.append(le16(0))
            out.append(name)
            out.append(e.data)

            central.append(le32(0x02014B50))
            central.append(le16(20)); central.append(le16(20)); central.append(le16(0x0800)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0x21))
            central.append(le32(crc)); central.append(le32(UInt32(e.data.count))); central.append(le32(UInt32(e.data.count)))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(0))
            central.append(le32(offset))
            central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x06054B50))
        out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(entries.count))); out.append(le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count))); out.append(le32(centralOffset))
        out.append(le16(0))
        return out
    }

    /// The files of the archive (folders skipped), using the central directory.
    public static func read(_ zip: Data, inflate: Inflate?) throws -> [Entry] {
        let bytes = [UInt8](zip)
        guard bytes.count >= 22 else { throw ZipError.notAZip }
        var eocd = -1
        var i = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 65_535)
        while i >= lowest {
            if u32(bytes, i) == 0x06054B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(u16(bytes, eocd + 10))
        var p = Int(u32(bytes, eocd + 16))
        var entries: [Entry] = []
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(bytes, p) == 0x02014B50 else { throw ZipError.damaged("central directory") }
            let method = u16(bytes, p + 10)
            let crc = u32(bytes, p + 16)
            let compressed = Int(u32(bytes, p + 20))
            let size = Int(u32(bytes, p + 24))
            let nameLen = Int(u16(bytes, p + 28))
            let extraLen = Int(u16(bytes, p + 30))
            let commentLen = Int(u16(bytes, p + 32))
            let local = Int(u32(bytes, p + 42))
            guard p + 46 + nameLen <= bytes.count else { throw ZipError.damaged("name") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen

            if name.hasSuffix("/") { continue }
            guard local + 30 <= bytes.count, u32(bytes, local) == 0x04034B50 else { throw ZipError.damaged(name) }
            let start = local + 30 + Int(u16(bytes, local + 26)) + Int(u16(bytes, local + 28))
            guard start + compressed <= bytes.count else { throw ZipError.damaged(name) }
            let raw = Data(bytes[start..<(start + compressed)])
            switch method {
            case 0:
                guard crc32(raw) == crc else { throw ZipError.damaged(name) }
                entries.append(Entry(name: name, data: raw))
            case 8:
                guard let inflate else { throw ZipError.unsupported("compressed entries") }
                entries.append(Entry(name: name, data: try inflate(raw, size)))
            default:
                throw ZipError.unsupported("method \(method)")
            }
        }
        return entries
    }

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }

    private static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8)]) }
    private static func le32(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)])
    }
    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
