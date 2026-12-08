import XCTest
@testable import NowfrogCore

func smileItem(_ name: String, folder: SmileFolder = .ai, day: Int = 1, tag: String? = nil, model: String? = nil,
               categorized: Bool? = nil, prompt: String? = nil, pending: Bool = false) -> SmileMedia {
    SmileMedia(name: name, folder: folder, kind: SmileNames.kind(name) ?? .image,
               date: Date(timeIntervalSince1970: TimeInterval(1_790_000_000 + day * 86_400)), size: 100, etag: "e-\(name)",
               tag: tag, model: model, prompt: prompt, categorized: categorized ?? (tag != nil || model != nil || folder == .tiky),
               pendingUpload: pending)
}

final class SmileQueryTests: XCTestCase {
    let media: [SmileMedia] = [
        smileItem("a.jpg", day: 1, tag: "landscape", model: "Flux"),
        smileItem("b.png", day: 3, tag: "portrait", model: "Midjourney"),
        smileItem("c.mp4", day: 2, tag: "landscape", model: "Midjourney"),
        smileItem("d.jpg", day: 4),
        smileItem("s1.mp4", folder: .tiky, day: 5),
    ]

    func testGalleryIsAIOnlyNewestFirst() {
        let r = SmileQuery.gallery(media, favorites: [], filter: SmileGalleryFilter())
        XCTAssertEqual(r.map(\.name), ["d.jpg", "b.png", "c.mp4", "a.jpg"])
    }

    func testTypeFilters() {
        var f = SmileGalleryFilter()
        f.type = .photos
        XCTAssertEqual(SmileQuery.gallery(media, favorites: [], filter: f).map(\.name), ["d.jpg", "b.png", "a.jpg"])
        f.type = .videos
        XCTAssertEqual(SmileQuery.gallery(media, favorites: [], filter: f).map(\.name), ["c.mp4"])
        f.type = .favorites
        XCTAssertEqual(SmileQuery.gallery(media, favorites: ["ai/a.jpg", "tiky/s1.mp4"], filter: f).map(\.name), ["a.jpg"])
    }

    func testTagsOrWithinAGroupAndAcrossGroups() {
        var f = SmileGalleryFilter()
        f.tags = ["landscape", "portrait"]
        XCTAssertEqual(SmileQuery.gallery(media, favorites: [], filter: f).map(\.name), ["b.png", "c.mp4", "a.jpg"])
        f.models = ["Midjourney"]
        XCTAssertEqual(SmileQuery.gallery(media, favorites: [], filter: f).map(\.name), ["b.png", "c.mp4"])
        f.tags = ["landscape"]
        XCTAssertEqual(SmileQuery.gallery(media, favorites: [], filter: f).map(\.name), ["c.mp4"])
    }

    func testSearchMatchesNameTagModelPrompt() {
        var m = media
        m[0].prompt = "Misty Valley"
        var f = SmileGalleryFilter()
        f.search = "valley"
        XCTAssertEqual(SmileQuery.gallery(m, favorites: [], filter: f).map(\.name), ["a.jpg"])
        f.search = "midj"
        XCTAssertEqual(SmileQuery.gallery(m, favorites: [], filter: f).map(\.name), ["b.png", "c.mp4"])
    }

    func testUntaggedAndVocabularies() {
        XCTAssertEqual(SmileQuery.untagged(media).map(\.name), ["d.jpg"])
        XCTAssertEqual(SmileQuery.tags(media), ["landscape", "portrait"])
        XCTAssertEqual(SmileQuery.models(media), ["Flux", "Midjourney"])
        let choices = SmileQuery.modelChoices(media)
        XCTAssertEqual(Array(choices.prefix(2)), ["Flux", "Midjourney"])
        XCTAssertEqual(choices.filter { $0 == "Midjourney" }.count, 1, "presets are not repeated")
        XCTAssertTrue(choices.contains("Stable Diffusion"))
        XCTAssertEqual(choices.last, "Other")
    }

    func testShortsOrderPutsFreshUploadsFirstThenShuffles() {
        let shorts = (1...6).map { smileItem("s\($0).mp4", folder: .tiky, day: $0) }
        var rng = SmileSeededGenerator(seed: 7)
        let order = SmileQuery.shortsOrder(shorts, first: ["tiky/s2.mp4"], using: &rng)
        XCTAssertEqual(order.first?.name, "s2.mp4")
        XCTAssertEqual(Set(order.map(\.key)), Set(shorts.map(\.key)))
        var rng2 = SmileSeededGenerator(seed: 7)
        XCTAssertEqual(order, SmileQuery.shortsOrder(shorts, first: ["tiky/s2.mp4"], using: &rng2), "same seed, same order")
    }

    func testCounts() {
        let c = SmileQuery.counts(media, favorites: ["ai/a.jpg"])
        XCTAssertEqual(c, SmileCounts(photos: 3, videos: 1, shorts: 1, favorites: 1, untagged: 1, bytes: 500))
    }
}

/// Deterministic generator for shuffles in tests (SplitMix64).
struct SmileSeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
