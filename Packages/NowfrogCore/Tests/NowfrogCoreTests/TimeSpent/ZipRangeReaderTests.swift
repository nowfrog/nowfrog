import Foundation
import Testing
@testable import NowfrogCore

/// Synthetic ZIP / ZIP64 archives for the range reader (no real Takeout).
enum ZipFixture {
    struct Member {
        var name: String
        /// What the archive stores (already "compressed" for method 8).
        var stored: Data
        var size: Int
        var crc: UInt32
        var method: UInt16
    }

    static func stored(_ name: String, _ data: Data) -> Member {
        Member(name: name, stored: data, size: data.count, crc: StoredZip.crc32(data), method: 0)
    }

    /// A "deflated" member whose compressed form is the bytes reversed (the tests' fake inflate reverses them back).
    static func fakeDeflated(_ name: String, _ data: Data) -> Member {
        Member(name: name, stored: Data(data.reversed()), size: data.count, crc: StoredZip.crc32(data), method: 8)
    }

    static let reverseInflate: StoredZip.Inflate = { raw, _ in Data(raw.reversed()) }

    private static func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    private static func le32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
    private static func le64(_ v: Int) -> [UInt8] { (0..<8).map { UInt8((v >> (8 * $0)) & 0xFF) } }

    /// The archive and, per member, where its data starts. `zip64`: every size and offset in the ZIP64 records.
    static func make(_ members: [Member], zip64: Bool = false, comment: String = "") -> (zip: Data, dataStart: [Int]) {
        var out: [UInt8] = []
        var offsets: [Int] = [], starts: [Int] = []
        for m in members {
            let name = Array(m.name.utf8)
            offsets.append(out.count)
            out += le32(0x04034B50) + le16(zip64 ? 45 : 20) + le16(0x0800) + le16(Int(m.method)) + le16(0) + le16(0x21)
            out += le32(Int(m.crc))
            out += zip64 ? le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) : le32(m.stored.count) + le32(m.size)
            let localExtra: [UInt8] = zip64 ? le16(1) + le16(16) + le64(m.size) + le64(m.stored.count) : []
            out += le16(name.count) + le16(localExtra.count) + name + localExtra
            starts.append(out.count)
            out += [UInt8](m.stored)
        }
        let cdStart = out.count
        for (i, m) in members.enumerated() {
            let name = Array(m.name.utf8)
            let extra: [UInt8] = zip64 ? le16(1) + le16(24) + le64(m.size) + le64(m.stored.count) + le64(offsets[i]) : []
            out += le32(0x02014B50) + le16(45) + le16(zip64 ? 45 : 20) + le16(0x0800) + le16(Int(m.method)) + le16(0) + le16(0x21)
            out += le32(Int(m.crc))
            out += zip64 ? le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF) : le32(m.stored.count) + le32(m.size)
            out += le16(name.count) + le16(extra.count) + le16(0) + le16(0) + le16(0) + le32(0)
            out += zip64 ? le32(0xFFFF_FFFF) : le32(offsets[i])
            out += name + extra
        }
        let cdSize = out.count - cdStart
        if zip64 {
            let record = out.count
            out += le32(0x06064B50) + le64(44) + le16(45) + le16(45) + le32(0) + le32(0)
            out += le64(members.count) + le64(members.count) + le64(cdSize) + le64(cdStart)
            out += le32(0x07064B50) + le32(0) + le64(record) + le32(1)
        }
        let c = Array(comment.utf8)
        out += le32(0x06054B50) + le16(0) + le16(0)
        out += zip64 ? le16(0xFFFF) + le16(0xFFFF) + le32(0xFFFF_FFFF) + le32(0xFFFF_FFFF)
                     : le16(members.count) + le16(members.count) + le32(cdSize) + le32(cdStart)
        out += le16(c.count) + c
        return (Data(out), starts)
    }
}

/// Serves byte ranges of an in-memory archive and remembers them.
final class RangeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _ranges: [Range<Int>] = []
    var ranges: [Range<Int>] { lock.withLock { _ranges } }
    let data: Data
    init(_ data: Data) { self.data = data }

    func fetch(_ offset: Int64, _ length: Int) -> Data {
        let r = Int(offset)..<(Int(offset) + length)
        lock.withLock { _ranges.append(r) }
        return data.subdata(in: r)
    }

    var bytesRead: Int { ranges.reduce(0) { $0 + $1.count } }
}

@Suite struct ZipRangeReaderTests {
    static let history = Data(#"[{"header":"YouTube","titleUrl":"https://www.youtube.com/watch?v=FAKEvid0001","time":"2026-12-20T10:00:00Z"}]"#.utf8)
    static let member = "Takeout/YouTube and YouTube Music/history/watch-history.json"

    func archive(zip64: Bool) -> (Data, [Int]) {
        let big = Data(repeating: 0x42, count: 300_000) // a photo the reader must never download
        return ZipFixture.make([
            ZipFixture.stored("Takeout/Google Foto/2026/IMG_0001.jpg", big),
            ZipFixture.stored("Takeout/YouTube and YouTube Music/", Data()),
            ZipFixture.fakeDeflated(Self.member, Self.history),
            ZipFixture.stored("Takeout/Chrome/History.json", Data("{}".utf8)),
        ], zip64: zip64, comment: "synthetic takeout")
    }

    @Test(arguments: [false, true])
    func readsOnlyTheDirectoryAndTheOneMember(zip64: Bool) async throws {
        let (zip, starts) = archive(zip64: zip64)
        let log = RangeLog(zip)
        let reader = ZipRangeReader(size: Int64(zip.count)) { log.fetch($0, $1) }
        let entries = try await reader.entries()
        #expect(entries.map(\.name) == ["Takeout/Google Foto/2026/IMG_0001.jpg", "Takeout/YouTube and YouTube Music/",
                                        Self.member, "Takeout/Chrome/History.json"])
        #expect(entries[0].size == 300_000)
        #expect(entries[2].method == 8)
        #expect(entries[2].localHeaderOffset > 300_000)
        let names = YouTubeTakeout.historyMembers(entries.map(\.name))
        #expect(names == [Self.member])
        let e = try #require(entries.first { $0.name == names[0] })
        let data = try await reader.data(of: e, inflate: ZipFixture.reverseInflate)
        #expect(data == Self.history)
        // the photo is not downloaded: at most the end of it falls in the 8 KB tail read for the EOCD
        let photo = starts[0]..<(starts[0] + 300_000)
        let photoBytes = log.ranges.reduce(0) { $0 + ($1.clamped(to: photo).count) }
        #expect(photoBytes < 8192)
        #expect(log.bytesRead < 10_000)
    }

    @Test func aLongArchiveCommentNeedsTheLongTail() async throws {
        let comment = String(repeating: "c", count: 20_000)
        let (zip, _) = ZipFixture.make([ZipFixture.stored(Self.member, Self.history)], comment: comment)
        let log = RangeLog(zip)
        let reader = ZipRangeReader(size: Int64(zip.count)) { log.fetch($0, $1) }
        let e = try await reader.entries()
        #expect(e.map(\.name) == [Self.member])
        #expect(try await reader.data(of: e[0], inflate: ZipFixture.reverseInflate) == Self.history)
    }

    @Test func storedMembersAreCRCChecked() async throws {
        let (zip, starts) = ZipFixture.make([ZipFixture.stored("Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.html", Data("<html></html>".utf8))])
        var bad = zip
        bad[starts[0]] ^= 0xFF
        let reader = ZipRangeReader(size: Int64(bad.count)) { [bad] o, l in bad.subdata(in: Int(o)..<(Int(o) + l)) }
        let e = try await reader.entries()[0]
        await #expect(throws: ZipRangeReader.ReadError.self) { _ = try await reader.data(of: e, inflate: ZipFixture.reverseInflate) }
        let good = ZipRangeReader(size: Int64(zip.count)) { o, l in zip.subdata(in: Int(o)..<(Int(o) + l)) }
        #expect(try await good.data(of: try await good.entries()[0], inflate: ZipFixture.reverseInflate) == Data("<html></html>".utf8))
    }

    @Test func refusesWhatIsNotAZipAndHugeParts() async throws {
        let junk = Data(repeating: 7, count: 5000)
        let r = ZipRangeReader(size: Int64(junk.count)) { o, l in junk.subdata(in: Int(o)..<(Int(o) + l)) }
        await #expect(throws: ZipRangeReader.ReadError.notAZip) { _ = try await r.entries() }
        let (zip, _) = archive(zip64: false)
        var small = ZipRangeReader(size: Int64(zip.count)) { o, l in zip.subdata(in: Int(o)..<(Int(o) + l)) }
        let entries = try await small.entries()
        small.maxRead = 1000
        await #expect(throws: ZipRangeReader.ReadError.self) { _ = try await small.data(of: entries[0], inflate: ZipFixture.reverseInflate) }
    }

    // MARK: Hostile values

    static func find(_ sig: UInt32, in d: Data, last: Bool = false) -> Int {
        let b = [UInt8](d)
        let idx = Array(0...(b.count - 4))
        let hit = (last ? idx.reversed() : idx).first { ZipRangeReader.u32(b, $0) == sig }
        return hit!
    }

    static func patch(_ d: inout Data, _ at: Int, _ v: UInt64) {
        for i in 0..<8 { d[at + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) }
    }

    func zip64() -> Data {
        ZipFixture.make([ZipFixture.stored("Takeout/a.txt", Data("abc".utf8)), ZipFixture.fakeDeflated(Self.member, Self.history)], zip64: true).zip
    }

    func reader(_ d: Data) -> ZipRangeReader {
        ZipRangeReader(size: Int64(d.count)) { o, l in
            // the reader must never ask for a range outside the archive
            guard o >= 0, l >= 0, Int(o) <= d.count, l <= d.count - Int(o) else { throw ZipRangeReader.ReadError.damaged("test: bad range") }
            return d.subdata(in: Int(o)..<(Int(o) + l))
        }
    }

    @Test(arguments: [
        (field: "record cdOffset", value: UInt64.max),
        (field: "record cdOffset", value: UInt64(Int64.max)),
        (field: "record cdSize", value: UInt64(Int64.max)),
        (field: "record cdSize", value: UInt64.max),
        (field: "locator record", value: UInt64.max),
        (field: "locator record", value: UInt64(Int64.max) - 10),
    ])
    func overflowingDirectoryValuesAreDamagedNotATrap(field: String, value: UInt64) async throws {
        var d = zip64()
        let record = Self.find(0x0606_4B50, in: d, last: true), locator = Self.find(0x0706_4B50, in: d, last: true)
        switch field {
        case "record cdOffset": Self.patch(&d, record + 48, value)
        case "record cdSize": Self.patch(&d, record + 40, value)
        default: Self.patch(&d, locator + 8, value)
        }
        await #expect(throws: ZipRangeReader.ReadError.self) { _ = try await reader(d).entries() }
    }

    /// The ZIP64 extra field of the member's central entry: size, compressed size, local header offset.
    func memberExtra(_ d: Data) -> Int {
        let b = [UInt8](d)
        var p = Self.find(0x0201_4B50, in: d)
        while ZipRangeReader.u32(b, p) == 0x0201_4B50 {
            let n = Int(ZipRangeReader.u16(b, p + 28))
            let name = String(decoding: b[(p + 46)..<(p + 46 + n)], as: UTF8.self)
            if name == Self.member { return p + 46 + n + 4 }
            p += 46 + n + Int(ZipRangeReader.u16(b, p + 30))
        }
        fatalError("member not found")
    }

    @Test func overflowingMemberValuesAreRefused() async throws {
        let base = zip64()
        let extra = memberExtra(base)
        // compressed size past Int64.max: the directory itself is damaged
        var d = base
        Self.patch(&d, extra + 8, UInt64.max)
        await #expect(throws: ZipRangeReader.ReadError.self) { _ = try await reader(d).entries() }
        // a local header offset near Int64.max: refused before any read past the end
        d = base
        Self.patch(&d, extra + 16, UInt64(Int64.max) - 5)
        var r = reader(d)
        var e = try #require(try await r.entries().first { $0.name == Self.member })
        await #expect(throws: ZipRangeReader.ReadError.self) { _ = try await r.data(of: e, inflate: ZipFixture.reverseInflate) }
        // a huge declared size: too large, never inflated
        d = base
        Self.patch(&d, extra, UInt64(Int64.max))
        r = reader(d)
        e = try #require(try await r.entries().first { $0.name == Self.member })
        await #expect(throws: ZipRangeReader.ReadError.tooLarge(Int64.max)) {
            _ = try await r.data(of: e, inflate: { _, _ in Issue.record("inflate must not run"); return Data() })
        }
        // a compressed size past the end of the archive (but below the cap)
        d = base
        Self.patch(&d, extra + 8, UInt64(d.count))
        r = reader(d)
        e = try #require(try await r.entries().first { $0.name == Self.member })
        await #expect(throws: ZipRangeReader.ReadError.self) { _ = try await r.data(of: e, inflate: ZipFixture.reverseInflate) }
    }

    @Test func boundsChecksNeverOverflow() {
        #expect(ZipRangeReader.fits(0, 10, in: 10))
        #expect(!ZipRangeReader.fits(1, 10, in: 10))
        #expect(!ZipRangeReader.fits(Int64.max, Int64.max, in: 100))
        #expect(!ZipRangeReader.fits(50, Int64.max, in: 100))
        #expect(!ZipRangeReader.fits(-1, 1, in: 100))
        #expect(!ZipRangeReader.fits(1, -1, in: 100))
    }

    /// Deterministic noise (SplitMix64).
    struct Noise: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test(arguments: [false, true])
    func fuzzedArchivesThrowOrReadButNeverTrap(zip64: Bool) async {
        let base = zip64 ? self.zip64() : archive(zip64: false).0
        var rng = Noise(state: zip64 ? 64 : 32)
        // flips land in the last 4 KB (directory and records) most of the time: where the parsing is
        let hot = max(0, base.count - 4096)
        for _ in 0..<400 {
            var d = base
            for _ in 0..<Int.random(in: 1...6, using: &rng) {
                let at = Bool.random(using: &rng) ? Int.random(in: hot..<d.count, using: &rng) : Int.random(in: 0..<d.count, using: &rng)
                if Bool.random(using: &rng), at + 8 <= d.count {
                    Self.patch(&d, at, rng.next())
                } else {
                    d[at] = UInt8.random(in: 0...255, using: &rng)
                }
            }
            let r = reader(d)
            guard let entries = try? await r.entries() else { continue }
            for e in entries.prefix(8) { _ = try? await r.data(of: e, inflate: ZipFixture.reverseInflate) }
        }
    }
}
