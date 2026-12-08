import XCTest
@testable import NowfrogCore

/// SF `music/artwork.test.ts`, `visual/palette.test.ts` (+ golden values from SF run with Node), `auroraPalette.test.ts`.
final class ArtworkSizeTests: XCTestCase {
    let lh = "https://lh3.googleusercontent.com/Xk2b6aW5n9Qz0_pQh3cM1v-AbCdEf_GhIjKlMnOp"
    let yt3 = "https://yt3.ggpht.com/aBcD1234efGH5678-ijKLmnOP"

    func testRewritesWH() {
        XCTAssertEqual(ArtworkSize.remote("\(lh)=w120-h120-l90-rj", 544), "\(lh)=w544-h544-l90-rj")
        XCTAssertEqual(ArtworkSize.remote("\(lh)=w60-h60-p-l90-rj", 180), "\(lh)=w180-h180-p-l90-rj")
        let base = "https://yt3.googleusercontent.com/-AZqzAjzreN5sfVQO-klQBYdqcdE2J-dVHht67cjLarnp6c4tZrt4XFOhDQ"
        XCTAssertEqual(ArtworkSize.remote("\(base)=w120-h120-l90-rj", 1200), "\(base)=w1200-h1200-l90-rj")
    }
    func testRewritesS() {
        XCTAssertEqual(ArtworkSize.remote("\(yt3)=s88-c-k-c0x00ffffff-no-rj", 360), "\(yt3)=s360-c-k-c0x00ffffff-no-rj")
        XCTAssertEqual(ArtworkSize.remote("\(lh)=s120", 1200), "\(lh)=s1200")
    }
    func testLeavesOthers() {
        let u = "https://i.ytimg.com/vi/dQw4w9WgXcQ/sddefault.jpg?sqp=-oaymwEWCJADEOEBIAQqCghqEJQEGHgg6AJIWg&rs=AMzJL3k"
        XCTAssertEqual(ArtworkSize.remote(u, 1200), u)
        XCTAssertEqual(ArtworkSize.remote(lh, 544), lh)
        XCTAssertEqual(ArtworkSize.remote("\(lh)=rj", 544), "\(lh)=rj")
        XCTAssertEqual(ArtworkSize.remote("https://example.com/cover=w120-h120.jpg", 544), "https://example.com/cover=w120-h120.jpg")
        XCTAssertNil(ArtworkSize.atSize(nil, 544))
    }
    func testBucket() {
        XCTAssertEqual([84, 144, 181, 354, 500, 840, 3000].map(ArtworkSize.bucket), [180, 180, 360, 360, 544, 1200, 1200])
    }
    func testKeyAndFileName() {
        XCTAssertEqual(ArtworkSize.key("\(lh)=w120-h120-l90-rj"), lh)
        XCTAssertEqual(ArtworkSize.key("\(yt3)=s88-c-k-c0x00ffffff-no-rj"), yt3)
        let name = ArtworkSize.fileName("\(lh)=w120-h120-l90-rj")
        XCTAssertNotNil(name.range(of: "^[0-9a-f]{16}\\.jpg$", options: .regularExpression))
        XCTAssertEqual(ArtworkSize.fileName("\(lh)=w1200-h1200-l90-rj"), name)
        XCTAssertNotEqual(ArtworkSize.fileName("\(yt3)=s88"), name)
    }
}

final class PaletteTests: XCTestCase {
    func lum(_ hex: String) -> Double { Palette.luminance(Palette.hexToRgb(hex)) }
    func chroma(_ hex: String) -> Int { let c = Palette.hexToRgb(hex); return max(c.r, c.g, c.b) - min(c.r, c.g, c.b) }
    func px(_ rgb: [Int], _ n: Int) -> [Int] { Array((0..<n).map { _ in rgb }.joined()) }
    func check(_ c: [String]) {
        XCTAssertEqual(c.count, 9)
        for h in c {
            XCTAssertNotNil(h.range(of: "^#[0-9a-f]{6}$", options: .regularExpression), h)
            XCTAssertLessThanOrEqual(lum(h), 0.35)
        }
    }
    var golden: [Int] { (0..<256).flatMap { i in [(i * 37) % 256, (i * 91) % 256, (i * 53) % 256] } }

    func testQuantizeEmpty() { XCTAssertEqual(Palette.quantize([], 4), []) }
    func testQuantizeGolden() {
        XCTAssertEqual(Palette.quantize(golden, 5), [.init(r: 76, g: 150, b: 54), .init(r: 143, g: 57, b: 187), .init(r: 198, g: 74, b: 62),
                                                     .init(r: 188, g: 196, b: 162), .init(r: 45, g: 174, b: 183)])
    }
    func testQuantizeSeparatesAndSorts() {
        let out = Palette.quantize(px([250, 0, 0], 30) + px([0, 0, 250], 70) + px([0, 250, 0], 10), 3)
        XCTAssertEqual(out.count, 3)
        XCTAssertGreaterThan(out[0].b, 200); XCTAssertGreaterThan(out[1].r, 200); XCTAssertGreaterThan(out[2].g, 200)
    }
    func testBlackBars() {
        let out = Palette.quantize(px([0, 0, 0], 50) + px([200, 60, 40], 30) + px([40, 90, 200], 20), 3)
        XCTAssertGreaterThan(out[0].r, 150)
        for c in out { XCTAssertGreaterThan(max(c.r, c.g, c.b), 30) }
    }
    func testReallyDark() { XCTAssertEqual(Palette.quantize(px([2, 2, 2], 95) + px([200, 60, 40], 5), 2)[0], .init(r: 2, g: 2, b: 2)) }
    func testFewerCenters() { XCTAssertEqual(Palette.quantize(px([10, 20, 30], 50), 5), [.init(r: 10, g: 20, b: 30)]) }

    func testAuroraGolden() {
        let q = Palette.quantize(golden, 5)
        XCTAssertEqual(Palette.auroraColors(q), ["#94a06a", "#4c9636", "#407e2d", "#8f39bb", "#c64a3e", "#a93c32", "#78309d", "#8d3229", "#642883"])
        XCTAssertEqual(Palette.auroraColors([.init(r: 200, g: 40, b: 40)]),
                       ["#c8284d", "#c82828", "#a84122", "#a82222", "#c84d28", "#8c1c1c", "#742d17", "#5e1313", "#3a0c0c"])
        XCTAssertEqual(Palette.auroraColors([.init(r: 255, g: 255, b: 255)]),
                       ["#949494", "#787878", "#5e5e5e", "#4a4a4a", "#999999", "#383838", "#292929", "#111111", "#080808"])
        XCTAssertEqual(Palette.auroraColors([.init(r: 30, g: 60, b: 200), .init(r: 230, g: 80, b: 20), .init(r: 20, g: 150, b: 90), .init(r: 120, g: 120, b: 130)]),
                       ["#14965a", "#787882", "#c14311", "#65656d", "#e65014", "#a1380e", "#1e3cc8", "#1932a8", "#152a8c"])
        XCTAssertEqual(Palette.auroraColors([]), ["#404040", "#3a3a3a", "#343434", "#2e2e2e", "#464646", "#282828", "#222222", "#1c1c1c", "#161616"])
    }
    func testAuroraProperties() {
        check(Palette.auroraColors([.init(r: 255, g: 255, b: 255)]))
        let mono = Palette.auroraColors([.init(r: 200, g: 40, b: 40)])
        check(mono)
        XCTAssertGreaterThanOrEqual(Set(mono).count, 3)
        XCTAssertEqual(Set(Palette.auroraColors([.init(r: 255, g: 255, b: 255)])).count, 9)
        let c = Palette.auroraColors([.init(r: 30, g: 60, b: 200), .init(r: 230, g: 80, b: 20), .init(r: 20, g: 150, b: 90), .init(r: 120, g: 120, b: 130)])
        XCTAssertLessThanOrEqual([6, 7, 8].map { lum(c[$0]) }.max()!, [0, 1, 2, 3, 4, 5].map { lum(c[$0]) }.min()!)
        for i in [0, 1, 2, 3, 5] { XCTAssertGreaterThanOrEqual(chroma(c[4]), chroma(c[i])) }
        for h in Palette.auroraColors([]) { XCTAssertEqual(chroma(h), 0) }
        check(Palette.auroraColors([.init(r: 0, g: 0, b: 0)]))
    }
    func testFallbackGolden() {
        XCTAssertEqual(Palette.fallbackAuroraColors("track-1"), ["#9797ac", "#676780", "#515165", "#3a3a48", "#82829b", "#292932", "#1b1b22", "#0e0e14", "#030304"])
        XCTAssertEqual(Palette.fallbackAuroraColors("dQw4w9WgXcQ"), ["#1aad96", "#158e7a", "#1e5bff", "#117363", "#0041ef", "#0036c8", "#002da5", "#002486", "#06162e"])
    }
    func testFallbackValidForEveryPalette() {
        var seen = Set<String>()
        for i in 0..<60 { let c = Palette.fallbackAuroraColors("seed-\(i)"); check(c); seen.insert(c.joined()) }
        XCTAssertGreaterThan(seen.count, 1); XCTAssertLessThanOrEqual(seen.count, Palette.palettes.count)
    }
}

/// Fakes for AuroraPalette (SF fakeDeps).
actor FakePaletteStore {
    var saved: [String: [String]] = [:]
    var pixelCalls: [String] = []
    var getCalls = 0
    var pixels: [Int]? = AuroraPaletteTests.red
    var failGet = false
    func get(_ k: String) throws -> [String]? { getCalls += 1; if failGet { throw CocoaLikeError() }; return saved[k] }
    func save(_ k: String, _ c: [String]) { saved[k] = c }
    func px(_ u: String) -> [Int]? { pixelCalls.append(u); return pixels }
    func setPixels(_ p: [Int]?) { pixels = p }
    func setSaved(_ k: String, _ c: [String]) { saved[k] = c }
    func setFailGet() { failGet = true }
}
struct CocoaLikeError: Error {}

final class AuroraPaletteTests: XCTestCase {
    static let red = Array((0..<256).map { _ in [200, 30, 40] }.joined())
    static let blue = Array((0..<256).map { _ in [20, 60, 210] }.joined())
    let RED = Palette.auroraColors(Palette.quantize(red, 5))
    let BLUE = Palette.auroraColors(Palette.quantize(blue, 5))
    let A = PaletteTrack(id: "a", artworkUrl: "https://i.ytimg.com/vi/a/sddefault.jpg")
    let B = PaletteTrack(id: "b", artworkUrl: "https://i.ytimg.com/vi/b/sddefault.jpg")

    final class Clock: @unchecked Sendable { var ms: Int64 = 1_000_000 }

    func make(_ s: FakePaletteStore, clock: Clock = Clock(), onShow: @escaping @Sendable ([String]) -> Void = { _ in }) -> AuroraPalette {
        AuroraPalette(deps: AuroraPaletteDeps(
            getPalette: { try await s.get($0) },
            savePalette: { await s.save($0, $1) },
            artworkPixels: { url, _ in await s.px(url) },
            now: { clock.ms }), onShow: onShow)
    }

    func testComputesAndSaves() async {
        let s = FakePaletteStore(); let p = make(s)
        let c = await p.colorsFor(A)
        XCTAssertEqual(c, RED)
        let calls = await s.pixelCalls; XCTAssertEqual(calls, [A.artworkUrl!])
        let saved = await s.saved[A.artworkUrl!]; XCTAssertEqual(saved, RED)
    }
    func testGoogleArtworkSmallAndKey() async {
        let s = FakePaletteStore(); let p = make(s)
        _ = await p.colorsFor(PaletteTrack(id: "g", artworkUrl: "https://lh3.googleusercontent.com/abc=w544-h544-l90-rj"))
        let small = "https://lh3.googleusercontent.com/abc=w180-h180-l90-rj"
        let calls = await s.pixelCalls; XCTAssertEqual(calls, [small])
        let saved = await s.saved[small]; XCTAssertNotNil(saved)
        // another size of the same image: same key, no new computation
        _ = await make(s).colorsFor(PaletteTrack(id: "g", artworkUrl: "https://lh3.googleusercontent.com/abc=w120-h120-l90-rj"))
        let calls2 = await s.pixelCalls; XCTAssertEqual(calls2.count, 1)
    }
    func testUnavailableFallbackAndTTL() async {
        let s = FakePaletteStore(); await s.setPixels(nil); let clock = Clock(); let p = make(s, clock: clock)
        let c1 = await p.colorsFor(A); XCTAssertEqual(c1, Palette.fallbackAuroraColors("a"))
        _ = await p.colorsFor(A)
        var n = await s.pixelCalls.count; XCTAssertEqual(n, 1)
        clock.ms += AuroraPalette.failureTTLms + 1
        await s.setPixels(Self.red)
        let c3 = await p.colorsFor(A); XCTAssertEqual(c3, RED)
        n = await s.pixelCalls.count; XCTAssertEqual(n, 2)
        let saved = await s.saved.count; XCTAssertEqual(saved, 1)
    }
    func testNoArtwork() async {
        let s = FakePaletteStore(); let p = make(s)
        let c = await p.colorsFor(PaletteTrack(id: "x", artworkUrl: nil))
        XCTAssertEqual(c, Palette.fallbackAuroraColors("x"))
        let n = await s.pixelCalls.count; XCTAssertEqual(n, 0)
    }
    func testDatabaseCacheAndInvalidShape() async {
        let s = FakePaletteStore(); await s.setSaved(A.artworkUrl!, BLUE)
        let c = await make(s).colorsFor(A); XCTAssertEqual(c, BLUE)
        var n = await s.pixelCalls.count; XCTAssertEqual(n, 0)
        await s.setSaved(B.artworkUrl!, ["#zzzzzz"])
        let c2 = await make(s).colorsFor(B); XCTAssertEqual(c2, RED)
        n = await s.pixelCalls.count; XCTAssertEqual(n, 1)
    }
    func testConcurrentSameURLOneComputation() async {
        let s = FakePaletteStore(); let p = make(s)
        let a0 = A
        async let x = p.colorsFor(a0); async let y = p.colorsFor(a0)
        let (a, b) = await (x, y)
        XCTAssertEqual(a, RED); XCTAssertEqual(b, RED)
        let n = await s.pixelCalls.count; XCTAssertEqual(n, 1)
    }
    func testDatabaseErrorStillComputes() async {
        let s = FakePaletteStore(); await s.setFailGet()
        let c = await make(s).colorsFor(A); XCTAssertEqual(c, RED)
    }
    func testShowFirstFallbackThenReal() async {
        let s = FakePaletteStore(); let shown = Shown()
        let p = make(s, onShow: { c in shown.add(c) })
        await p.show(A)
        await p.idle()
        XCTAssertEqual(shown.all, [Palette.fallbackAuroraColors("a"), RED])
    }
    func testShowKnownAtOnceAndSameColorsOnce() async {
        let s = FakePaletteStore(); let shown = Shown()
        let p = make(s, onShow: { c in shown.add(c) })
        _ = await p.colorsFor(A)
        await p.show(A); await p.show(A); await p.idle()
        XCTAssertEqual(shown.all, [RED])
    }
    func testShowStaleResultDiscardedButSaved() async {
        let s = FakePaletteStore(); let shown = Shown()
        let p = make(s, onShow: { c in shown.add(c) })
        _ = await p.colorsFor(B)   // B known (red)
        await p.show(A)            // A computing…
        await p.show(B)            // …B shown at once
        await p.idle()
        XCTAssertEqual(shown.all.last, RED)
        let saved = await s.saved[A.artworkUrl!]; XCTAssertEqual(saved, RED)
    }
    func testShowNullKeepsColors() async {
        let s = FakePaletteStore(); let shown = Shown()
        let p = make(s, onShow: { c in shown.add(c) })
        await p.show(PaletteTrack(id: "x", artworkUrl: nil))
        await p.show(nil); await p.idle()
        XCTAssertEqual(shown.all, [Palette.fallbackAuroraColors("x")])
    }
}

final class Shown: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [[String]] = []
    func add(_ c: [String]) { lock.lock(); list.append(c); lock.unlock() }
    var all: [[String]] { lock.lock(); defer { lock.unlock() }; return list }
}

final class PageColorRgbRobustnessTests: XCTestCase {
    func testShortOrMalformedHexDoesNotCrash() {
        XCTAssertEqual(PageColor.rgb("#fff"), PageColor.RGB(r: 0, g: 0, b: 0))
        XCTAssertEqual(PageColor.rgb(""), PageColor.RGB(r: 0, g: 0, b: 0))
        XCTAssertEqual(PageColor.rgb("#12"), PageColor.RGB(r: 0, g: 0, b: 0))
        XCTAssertEqual(PageColor.rgb("#B0124A"), PageColor.RGB(r: 176, g: 18, b: 74))
    }
}
