import Foundation
import XCTest
@testable import NowfrogCore

/// A tiny JPEG header (SOI + SOF0 of `width`×`height`) followed by `tag`: passes `StagedImage.check` like a real
/// photo, and lets the fake pipelines tell the test photos apart.
func stagedJPEG(_ tag: String, width: Int = 16, height: Int = 16) -> Data {
    var b: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08]
    b += [UInt8(height >> 8 & 0xFF), UInt8(height & 0xFF), UInt8(width >> 8 & 0xFF), UInt8(width & 0xFF)]
    b += [0x01, 0x01, 0x11, 0x00]
    return Data(b) + Data(tag.utf8)
}

/// The tag after `stagedJPEG`'s header (the whole text for anything else).
func stagedTag(_ data: Data) -> String {
    let header = 15
    guard data.count >= header, data.prefix(2) == Data([0xFF, 0xD8]) else { return String(decoding: data, as: UTF8.self) }
    return String(decoding: data.dropFirst(header), as: UTF8.self)
}

private func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

private func png(_ width: Int, _ height: Int) -> Data {
    Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + be32(13) + Array("IHDR".utf8) + be32(width) + be32(height) + [8, 6, 0, 0, 0])
}

/// ftyp box, then a `meta`-like run holding one `ispe` box per size (a grid's full size and its tiles).
private func heic(_ major: String, _ compatible: [String], sizes: [(Int, Int)]) -> Data {
    var b = be32(16 + compatible.count * 4) + Array("ftyp".utf8) + Array(major.utf8) + [0, 0, 0, 0]
    for c in compatible { b += Array(c.utf8) }
    b += be32(8) + Array("meta".utf8)
    for (w, h) in sizes { b += be32(20) + Array("ispe".utf8) + [0, 0, 0, 0] + be32(w) + be32(h) }
    return Data(b)
}

/// Records whether the pipeline was ever handed the bytes.
final class RecordingWardrobePhotos: WardrobePhotoPreparing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    var calls: Int { lock.withLock { _calls } }

    func prepare(_ data: Data) async -> WardrobePreparedPhoto? {
        lock.withLock { _calls += 1 }
        return await FakeWardrobePhotos().prepare(data)
    }
}

final class ClaudeCommandStagedImageTests: XCTestCase {
    // MARK: Headers

    func testReadsTheSizeFromTheHeaderWithoutDecoding() {
        XCTAssertEqual(StagedImage.header(stagedJPEG("x", width: 4032, height: 3024)), .init(format: .jpeg, width: 4032, height: 3024))
        // APP0 before the frame header, and fill bytes before a marker.
        var withApp0: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x06] + Array("JFIF".utf8) + [0xFF, 0xFF]
        withApp0 += [0xC2, 0x00, 0x0B, 0x08, 0x01, 0x00, 0x02, 0x00, 0x01, 0x01, 0x11, 0x00]
        XCTAssertEqual(StagedImage.header(Data(withApp0)), .init(format: .jpeg, width: 512, height: 256), "progressive SOF2")
        XCTAssertEqual(StagedImage.header(png(1200, 800)), .init(format: .png, width: 1200, height: 800))
        XCTAssertEqual(StagedImage.header(heic("heic", ["mif1", "heic"], sizes: [(512, 512), (8064, 6048), (320, 240)])),
                       .init(format: .heic, width: 8064, height: 6048), "the grid's full size, not a tile or the thumbnail")
        XCTAssertEqual(StagedImage.header(heic("mif1", ["mif1", "heic"], sizes: [(100, 50)]))?.format, .heic)
    }

    func testRefusesWhatIsNotAJPEGPNGOrHEIC() {
        XCTAssertNil(StagedImage.header(heic("avif", ["mif1", "avif"], sizes: [(100, 100)])))
        XCTAssertNil(StagedImage.header(heic("mif1", ["mif1", "avif"], sizes: [(100, 100)])))
        XCTAssertNil(StagedImage.header(heic("heic", ["heic"], sizes: [])), "a HEIC that declares no size")
        XCTAssertNil(StagedImage.header(Data("GIF89a......".utf8)))
        XCTAssertNil(StagedImage.header(Data([0xFF, 0xD8, 0xFF, 0xDA, 0x00, 0x02])), "scan before any frame header")
        XCTAssertNil(StagedImage.header(Data([0xFF, 0xD8, 0xFF, 0xC0, 0x00])), "truncated")
        XCTAssertNil(StagedImage.header(Data()))
        XCTAssertThrowsError(try StagedImage.check(Data("GIF89a".utf8))) { e in
            XCTAssertEqual(e as? ClaudeCommandError, .failed("the photo is not a JPEG, PNG or HEIC image nowfrog can read"))
        }
    }

    func testRefusesDecompressionBombs() throws {
        XCTAssertNoThrow(try StagedImage.check(png(10_000, 10_000)), "100 MP is the limit")
        XCTAssertThrowsError(try StagedImage.check(png(12_000, 9_000))) { e in
            XCTAssertEqual(e as? ClaudeCommandError, .failed("the photo is too large (12000×9000 pixels; at most 100 MP)"))
        }
        XCTAssertThrowsError(try StagedImage.check(stagedJPEG("bomb", width: 65_535, height: 65_535)))
        XCTAssertThrowsError(try StagedImage.check(heic("heic", ["heic"], sizes: [(512, 512), (200_000, 200_000)])))
        XCTAssertThrowsError(try StagedImage.check(png(0xFFFF_FFFF, 0xFFFF_FFFF)), "no overflow on absurd sizes")
        XCTAssertThrowsError(try StagedImage.check(png(0, 100)))
        XCTAssertEqual(StagedImage.Header(format: .png, width: Int.max, height: 2).pixels, Int.max)
    }

    // MARK: Handlers

    private func photoApplier(_ env: CommandEnv, _ photos: any WardrobePhotoPreparing) -> ClaudeCommandApplier {
        var stores = env.stores
        stores.wardrobePhotos = photos
        return ClaudeCommandApplier(ledgerDirectory: env.root.appendingPathComponent("ImageState", isDirectory: true),
                                    stores: stores, calendar: env.cal, now: env.clock.closure)
    }

    func testABombNeverReachesThePipelineAndIsDeleted() async throws {
        let env = try makeCommandEnv(self)
        let photos = RecordingWardrobePhotos()
        let applier = photoApplier(env, photos)
        let id = UUID()
        _ = try await env.wardrobe.createItem(WardrobeItemDraft(), photo: nil, id: id)
        let file = UUID().uuidString
        let files = FakeCommandFiles([file: stagedJPEG("CUT bomb", width: 50_000, height: 50_000)])
        let r = await applier.apply([command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"\#(file)"}}"#)], files: files).results[0]
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(r.message, "the photo is too large (50000×50000 pixels; at most 100 MP)")
        XCTAssertEqual(photos.calls, 0)
        XCTAssertEqual(files.deleted, [file])
        let item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertNil(item.displayPhoto)
    }

    func testAnImageThePipelineCannotReadStillFailsWithItsReason() async throws {
        let env = try makeCommandEnv(self)
        let photos = RecordingWardrobePhotos()
        let id = UUID()
        _ = try await env.wardrobe.createItem(WardrobeItemDraft(), photo: nil, id: id)
        let file = UUID().uuidString
        let r = await photoApplier(env, photos).apply([command("wardrobe.item_photo", #"{"itemId":"\#(id)","photo":{"fileId":"\#(file)"}}"#)],
                                                      files: FakeCommandFiles([file: stagedJPEG("BROKEN")])).results[0]
        XCTAssertEqual(r.message, "the photo is not an image nowfrog can read")
        XCTAssertEqual(photos.calls, 1)
    }

    // MARK: Ledger

    func testACommandThatStoppedTheAppIsReportedFailedNotRunAgain() async throws {
        let dir = try makeTempDir(self).appendingPathComponent("State", isDirectory: true)
        let runs = Counter()
        let c = command("test.crashy")
        let relaunched = ClaudeCommandApplier(ledgerDirectory: dir, stores: ClaudeCommandStores())
        await relaunched.register("test.crashy") { _, _ in
            await runs.add()
            return nil
        }
        let first = ClaudeCommandApplier(ledgerDirectory: dir, stores: ClaudeCommandStores())
        await first.register("test.crashy") { _, _ in
            await runs.add()
            // The app dies here; at the next launch (a new applier over the same ledger) the command comes again.
            let again = await relaunched.apply([c]).results[0]
            XCTAssertEqual(again, ClaudeCommandResult(id: c.id, status: .failed, message: ClaudeCommandApplier.interruptedMessage))
            let ledger = try String(contentsOf: dir.appendingPathComponent("\(ClaudeCommandApplier.ledgerName).json"), encoding: .utf8)
            XCTAssertTrue(ledger.contains("inProgress"), ledger)
            return nil
        }
        let r = await first.apply([c]).results[0]
        XCTAssertEqual(r.status, .applied)
        let count = await runs.value
        XCTAssertEqual(count, 1, "never run again after the interruption")

        // A finished command leaves its real result, not the in-progress one.
        let later = ClaudeCommandApplier(ledgerDirectory: dir, stores: ClaudeCommandStores())
        let stored = await later.storedResult(c.id)
        XCTAssertEqual(stored?.status, .applied)
        let ledger = try String(contentsOf: dir.appendingPathComponent("\(ClaudeCommandApplier.ledgerName).json"), encoding: .utf8)
        XCTAssertFalse(ledger.contains("inProgress"), ledger)
    }
}

private actor Counter {
    var value = 0
    func add() { value += 1 }
}
