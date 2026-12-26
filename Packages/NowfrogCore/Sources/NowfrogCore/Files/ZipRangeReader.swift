import Foundation

/// Reads single members of a remote ZIP (a multi-GB Google Takeout export on Drive) with byte ranges only: the tail
/// for the End of Central Directory record (and the ZIP64 locator and record when the archive is past 4 GB or 65,535
/// entries), the central directory, then one member's local header and its compressed bytes. Nothing else of the
/// archive is downloaded.
public struct ZipRangeReader: Sendable {
    /// Bytes `[offset, offset + length)` of the archive.
    public typealias Fetch = @Sendable (_ offset: Int64, _ length: Int) async throws -> Data

    public struct Entry: Equatable, Sendable {
        public var name: String
        public var method: UInt16
        public var flags: UInt16
        public var crc: UInt32
        public var compressedSize: Int64
        public var size: Int64
        public var localHeaderOffset: Int64
    }

    public enum ReadError: Error, Equatable, LocalizedError {
        case notAZip
        case damaged(String)
        case unsupported(String)
        case tooLarge(Int64)

        public var errorDescription: String? {
            switch self {
            case .notAZip: return "not a ZIP archive"
            case .damaged(let what): return "damaged ZIP (\(what))"
            case .unsupported(let what): return "unsupported ZIP (\(what))"
            case .tooLarge(let n): return "ZIP part too large (\(n) bytes)"
            }
        }
    }

    public let size: Int64
    let fetch: Fetch
    /// The most bytes one read may ask for (the central directory, a member, a member once inflated): guards the
    /// phone's memory.
    public var maxRead: Int64
    public static let defaultMaxRead: Int64 = 200 * 1024 * 1024

    public init(size: Int64, maxRead: Int64 = ZipRangeReader.defaultMaxRead, fetch: @escaping Fetch) {
        self.size = size
        self.maxRead = maxRead
        self.fetch = fetch
    }

    private func read(_ offset: Int64, _ length: Int64) async throws -> [UInt8] {
        guard Self.fits(offset, length, in: size) else { throw ReadError.damaged("range past the end") }
        guard length <= maxRead else { throw ReadError.tooLarge(length) }
        if length == 0 { return [] }
        let d = try await fetch(offset, Int(length))
        guard d.count == Int(length) else { throw ReadError.damaged("short read") }
        return [UInt8](d)
    }

    /// `[offset, offset + length)` lies within `[0, total)`, checked without an addition that could overflow.
    static func fits(_ offset: Int64, _ length: Int64, in total: Int64) -> Bool {
        offset >= 0 && length >= 0 && total >= 0 && offset <= total && length <= total - offset
    }

    /// A ZIP64 field as an Int64; past Int64.max the archive is damaged (never a trap).
    static func i64(_ b: [UInt8], _ i: Int, _ what: String) throws -> Int64 {
        guard let v = Int64(exactly: u64(b, i)) else { throw ReadError.damaged(what) }
        return v
    }

    // MARK: Directory

    struct Directory: Equatable {
        var count: Int64
        var offset: Int64
        var size: Int64
    }

    /// Where the central directory is (EOCD, or the ZIP64 record when the EOCD fields are saturated).
    func directory() async throws -> Directory {
        guard size >= 22 else { throw ReadError.notAZip }
        // Takeout writes no archive comment: the last 8 KB hold the EOCD (and the ZIP64 records); only a long comment
        // needs the whole 64 KB the format allows
        var tailLength = min(size, Self.shortTail)
        var tailStart = size - tailLength
        var tail = try await read(tailStart, tailLength)
        var eocd = Self.findEOCD(tail)
        if eocd < 0, tailLength < min(size, Self.longTail) {
            tailLength = min(size, Self.longTail)
            tailStart = size - tailLength
            tail = try await read(tailStart, tailLength)
            eocd = Self.findEOCD(tail)
        }
        guard eocd >= 0 else { throw ReadError.notAZip }
        var count = Int64(Self.u16(tail, eocd + 10))
        var cdSize = Int64(Self.u32(tail, eocd + 12))
        var cdOffset = Int64(Self.u32(tail, eocd + 16))
        let saturated = count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF
        let loc = eocd - 20
        if loc >= 0, Self.u32(tail, loc) == 0x0706_4B50 {
            let recordOffset = try Self.i64(tail, loc + 8, "ZIP64 locator")
            let record: [UInt8]
            if recordOffset >= tailStart, Self.fits(recordOffset - tailStart, 56, in: Int64(tail.count)) {
                let at = Int(recordOffset - tailStart)
                record = Array(tail[at..<(at + 56)])
            } else {
                record = try await read(recordOffset, 56)
            }
            guard Self.u32(record, 0) == 0x0606_4B50 else { throw ReadError.damaged("ZIP64 end record") }
            count = try Self.i64(record, 32, "ZIP64 entry count")
            cdSize = try Self.i64(record, 40, "ZIP64 central directory size")
            cdOffset = try Self.i64(record, 48, "ZIP64 central directory offset")
        } else if saturated {
            throw ReadError.damaged("ZIP64 locator missing")
        }
        guard Self.fits(cdOffset, cdSize, in: size) else { throw ReadError.damaged("central directory bounds") }
        return Directory(count: count, offset: cdOffset, size: cdSize)
    }

    static let shortTail: Int64 = 8192
    static let longTail: Int64 = 22 + 65_535 + 20

    /// The last End of Central Directory signature whose comment fits in what was read; -1 when none.
    static func findEOCD(_ tail: [UInt8]) -> Int {
        var i = tail.count - 22
        while i >= 0 {
            if u32(tail, i) == 0x0605_4B50, i + 22 + Int(u16(tail, i + 20)) <= tail.count { return i }
            i -= 1
        }
        return -1
    }

    /// Every entry of the central directory (folders included), ZIP64 sizes and offsets resolved.
    public func entries() async throws -> [Entry] {
        let dir = try await directory()
        let b = try await read(dir.offset, dir.size)
        var out: [Entry] = []
        out.reserveCapacity(Int(min(dir.count, 1_000_000)))
        var p = 0
        while p + 46 <= b.count, Self.u32(b, p) == 0x0201_4B50 {
            let flags = Self.u16(b, p + 8)
            let method = Self.u16(b, p + 10)
            let crc = Self.u32(b, p + 16)
            var compressed = Int64(Self.u32(b, p + 20))
            var uncompressed = Int64(Self.u32(b, p + 24))
            let nameLen = Int(Self.u16(b, p + 28)), extraLen = Int(Self.u16(b, p + 30)), commentLen = Int(Self.u16(b, p + 32))
            var local = Int64(Self.u32(b, p + 42))
            let nameEnd = p + 46 + nameLen
            guard nameEnd + extraLen <= b.count else { throw ReadError.damaged("central directory entry") }
            let name = String(decoding: b[(p + 46)..<nameEnd], as: UTF8.self)
            if uncompressed == 0xFFFF_FFFF || compressed == 0xFFFF_FFFF || local == 0xFFFF_FFFF {
                // ZIP64 extended information (0x0001): only the saturated fields, in this order
                var e = nameEnd
                let end = nameEnd + extraLen
                while e + 4 <= end {
                    let id = Self.u16(b, e), len = Int(Self.u16(b, e + 2))
                    guard e + 4 + len <= end else { break }
                    if id == 0x0001 {
                        var q = e + 4
                        let fieldEnd = e + 4 + len
                        func next() throws -> Int64 {
                            guard q + 8 <= fieldEnd else { throw ReadError.damaged("ZIP64 extra field of \(name)") }
                            defer { q += 8 }
                            return try Self.i64(b, q, "ZIP64 extra field of \(name)")
                        }
                        if uncompressed == 0xFFFF_FFFF { uncompressed = try next() }
                        if compressed == 0xFFFF_FFFF { compressed = try next() }
                        if local == 0xFFFF_FFFF { local = try next() }
                        break
                    }
                    e += 4 + len
                }
            }
            out.append(Entry(name: name, method: method, flags: flags, crc: crc, compressedSize: compressed,
                             size: uncompressed, localHeaderOffset: local))
            p = nameEnd + extraLen + commentLen
        }
        return out
    }

    // MARK: Members

    /// The member's stored bytes (still compressed when `method` is 8), read after its local header. Every offset
    /// and size is bounds-checked against the archive without additions that could overflow.
    public func compressedData(of entry: Entry) async throws -> Data {
        guard entry.flags & 0x1 == 0 else { throw ReadError.unsupported("encrypted member") }
        guard Self.fits(entry.localHeaderOffset, 30, in: size) else { throw ReadError.damaged("local header of \(entry.name)") }
        guard entry.compressedSize <= maxRead else { throw ReadError.tooLarge(entry.compressedSize) }
        let header = try await read(entry.localHeaderOffset, 30)
        guard Self.u32(header, 0) == 0x0403_4B50 else { throw ReadError.damaged("local header") }
        let afterHeader = entry.localHeaderOffset + 30 // fits: checked above
        let variable = Int64(Self.u16(header, 26)) + Int64(Self.u16(header, 28))
        guard Self.fits(afterHeader, variable, in: size) else { throw ReadError.damaged("local header of \(entry.name)") }
        let start = afterHeader + variable
        guard Self.fits(start, entry.compressedSize, in: size) else { throw ReadError.damaged("data of \(entry.name)") }
        return Data(try await read(start, entry.compressedSize))
    }

    /// The member's bytes: stored as they are (CRC checked), deflated through `inflate` (the app: Apple's raw
    /// deflate decoder; Foundation alone has none).
    public func data(of entry: Entry, inflate: StoredZip.Inflate) async throws -> Data {
        guard entry.size >= 0, entry.compressedSize >= 0 else { throw ReadError.damaged("sizes of \(entry.name)") }
        guard entry.size <= maxRead else { throw ReadError.tooLarge(entry.size) }
        let raw = try await compressedData(of: entry)
        switch entry.method {
        case 0:
            guard StoredZip.crc32(raw) == entry.crc else { throw ReadError.damaged("CRC of \(entry.name)") }
            return raw
        case 8:
            let out = try inflate(raw, Int(entry.size))
            guard Int64(out.count) == entry.size else { throw ReadError.damaged("inflated size of \(entry.name)") }
            guard StoredZip.crc32(out) == entry.crc else { throw ReadError.damaged("CRC of \(entry.name)") }
            return out
        default:
            throw ReadError.unsupported("method \(entry.method)")
        }
    }

    // MARK: Little-endian

    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32 }
}
