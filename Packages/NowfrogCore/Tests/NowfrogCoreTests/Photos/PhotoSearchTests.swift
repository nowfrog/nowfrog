import Foundation
import XCTest
@testable import NowfrogCore

/// The search rules shared with the Worker (`worker/test/fixtures/photo-search.json`).
final class PhotoSearchTests: XCTestCase {
    struct Fixture: Decodable {
        struct Vocab: Decodable { let it: [String]; let en: [String]; let prompt: String; let v: [Float] }
        struct Photo: Decodable {
            let id: String; let taken: String?; let kind: String; let place: String?; let text: String?
            let faces: [PhotoFace]; let v: [Float]
            let tags: [PhotoTag]?; let colors: [String]?; let flags: [String]?
        }
        struct Case: Decodable { let q: String; let ids: [String] }
        let conceptMin: Float
        let vocab: [Vocab]
        let photos: [Photo]
        let library: PhotoLibraryState
        let cases: [Case]
    }

    static func fixture() throws -> Fixture {
        let file = URL(fileURLWithPath: #filePath)
        let root = (0..<6).reduce(file) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("worker/test/fixtures/photo-search.json"))
        return try JSONDecoder().decode(Fixture.self, from: data)
    }

    static func index(_ f: Fixture) -> PhotoSearchIndex {
        let photos = f.photos.map {
            PhotoEntry(id: $0.id, path: "x/\($0.id).jpg", taken: $0.taken, kind: $0.kind, place: $0.place, text: $0.text, faces: $0.faces,
                       tags: $0.tags ?? [], colors: $0.colors ?? [], flags: $0.flags ?? [])
        }
        let vocab = f.vocab.map { PhotoVocabEntry(it: $0.it, en: $0.en, prompt: $0.prompt) }
        return PhotoSearchIndex(photos: photos, vectors: f.photos.flatMap(\.v), vocab: vocab,
                                vocabVectors: f.vocab.flatMap(\.v), dim: 4, conceptMin: f.conceptMin)
    }

    func testSharedCases() throws {
        let f = try Self.fixture()
        XCTAssertGreaterThan(f.cases.count, 15)
        let idx = Self.index(f)
        for c in f.cases {
            let ids = idx.search(c.q, library: f.library).map { idx.photos[$0.index].id }
            XCTAssertEqual(ids, c.ids, "query \"\(c.q)\"")
        }
    }

    func testNormalizeStripsAccentsAndSplits() {
        XCTAssertEqual(PhotoText.tokens("Città di Forlì, fuochi d'artificio!"), ["citta", "di", "forli", "fuochi", "d", "artificio"])
        XCTAssertEqual(PhotoText.tokens("  "), [])
        XCTAssertEqual(PhotoText.tokens("Été 2019"), ["ete", "2019"])
    }

    func testVariants() {
        XCTAssertTrue(PhotoText.variants("barche").contains("barca"))
        XCTAssertTrue(PhotoText.variants("cuochi").contains("cuoco"))
        XCTAssertTrue(PhotoText.variants("laghi").contains("lago"))
        XCTAssertTrue(PhotoText.variants("alghe").contains("alga"))
        XCTAssertTrue(PhotoText.variants("gatti").contains("gatto"))
        XCTAssertTrue(PhotoText.variants("fiori").contains("fiore"))
        XCTAssertTrue(PhotoText.variants("negozi").contains("negozio"))
        XCTAssertTrue(PhotoText.variants("case").contains("casa"))
        XCTAssertTrue(PhotoText.variants("spiagge").contains("spiaggia"))
        XCTAssertTrue(PhotoText.variants("arance").contains("arancia"))
        XCTAssertTrue(PhotoText.variants("puppies").contains("puppy"))
        XCTAssertTrue(PhotoText.variants("beaches").contains("beach"))
        XCTAssertTrue(PhotoText.variants("dogs").contains("dog"))
        XCTAssertEqual(PhotoText.variants("mare").first, "mare")
    }

    func testDatesItalianAndEnglish() {
        let q = PhotoQuery.parse("agosto 2019", vocab: PhotoVocabMatcher(entries: []))
        XCTAssertEqual(q.years, [2019])
        XCTAssertEqual(q.months, [8])
        XCTAssertEqual(PhotoQuery.parse("summer", vocab: .init(entries: [])).months, [6, 7, 8])
        XCTAssertEqual(PhotoQuery.parse("inverno", vocab: .init(entries: [])).months, [12, 1, 2])
        XCTAssertEqual(PhotoQuery.parse("March April", vocab: .init(entries: [])).months, [3, 4])
        XCTAssertEqual(PhotoQuery.parse("1850", vocab: .init(entries: [])).years, [])
        XCTAssertEqual(PhotoQuery.parse("1850", vocab: .init(entries: [])).textWords, ["1850"])
    }

    func testFiltersOnTopOfTheQuery() throws {
        let f = try Self.fixture()
        let idx = Self.index(f)
        var filter = PhotoFilter()
        filter.favorites = true
        XCTAssertEqual(idx.search("", library: f.library, filter: filter).map { idx.photos[$0.index].id }, ["p3"])
        filter = PhotoFilter()
        filter.album = "a1"
        XCTAssertEqual(idx.search("mare", library: f.library, filter: filter).map { idx.photos[$0.index].id }, ["p3", "p1"])
        filter = PhotoFilter()
        filter.person = 2
        XCTAssertEqual(idx.search("", library: f.library, filter: filter).map { idx.photos[$0.index].id }, ["p4", "p3"])
        filter = PhotoFilter()
        filter.kind = "video"
        XCTAssertEqual(idx.search("", library: f.library, filter: filter).map { idx.photos[$0.index].id }, ["p5"])
    }

    func testWithoutVectorsConceptWordsMatchText() throws {
        let f = try Self.fixture()
        let photos = f.photos.map { PhotoEntry(id: $0.id, path: "x", taken: $0.taken, kind: $0.kind, place: $0.place, text: $0.text, faces: $0.faces) }
        let idx = PhotoSearchIndex(photos: photos, vectors: nil, vocab: f.vocab.map { PhotoVocabEntry(it: $0.it, en: $0.en, prompt: $0.prompt) },
                                   vocabVectors: nil, dim: 4, conceptMin: 0.2)
        XCTAssertEqual(idx.search("barca", library: f.library).map { idx.photos[$0.index].id }, ["p5"])
    }

    func testColourAdjectivesAgreeAndFlagPhrasesWin() throws {
        let f = try Self.fixture()
        let idx = Self.index(f)
        let red = f.vocab.firstIndex { $0.it.first == "rosso" }
        for w in ["rosso", "rossa", "rossi", "rosse", "Red", "reds"] {
            XCTAssertEqual(PhotoQuery.parse(w, table: idx.table).terms,
                           [PhotoQueryTerm(labels: ["red"], entry: red, text: w.lowercased())], w)
        }
        let none = PhotoTermTable(vocab: .init(entries: []), labels: [])
        XCTAssertEqual(PhotoQuery.parse("foto in bianco e nero", table: none).terms.map(\.labels), [["black and white"]])
        XCTAssertEqual(PhotoQuery.parse("black and white photos", table: none).terms.map(\.labels), [["black and white"]])
        XCTAssertEqual(PhotoQuery.parse("schermate", table: none).terms.map(\.labels), [["screenshot"]])
        XCTAssertEqual(PhotoQuery.parse("screenshots", table: none).terms.map(\.labels), [["screenshot"]])
        XCTAssertEqual(PhotoQuery.parse("scontrini", table: none).terms.map(\.labels), [["receipt"]])
        XCTAssertEqual(PhotoQuery.parse("video brevi", table: none).terms.map(\.labels), [["short video"]])
        XCTAssertEqual(PhotoQuery.parse("auto bianche", table: none).terms.map(\.labels), [["white"]])
        XCTAssertEqual(PhotoQuery.parse("auto bianche", table: none).textWords, ["auto"])
        let withLabel = PhotoTermTable(vocab: .init(entries: []), labels: ["sunset"])
        XCTAssertEqual(PhotoQuery.parse("sunsets", table: withLabel).terms, [PhotoQueryTerm(labels: ["sunset"], entry: nil, text: "sunsets")])
    }

    func testItalianTermsAskForTheEnglishLabel() {
        let vocab = PhotoVocabMatcher(entries: [
            PhotoVocabEntry(it: ["tramonto", "tramonti"], en: ["sunset", "sunsets"], prompt: "a photo of a sunset"),
            PhotoVocabEntry(it: ["gruppo di amici"], en: ["group of friends"], prompt: "a photo of a group of friends"),
            PhotoVocabEntry(it: ["spiaggia", "spiagge"], en: ["beach", "beaches"], prompt: "a photo of a beach"),
        ])
        XCTAssertEqual(vocab.entries.map(\.label), ["sunset", "group of friends", "beach"])
        let table = PhotoTermTable(vocab: vocab, labels: ["sunset", "beach"])
        for (q, label, entry) in [("tramonti", "sunset", 0), ("Sunsets", "sunset", 0), ("gruppo di amici", "group of friends", 1),
                                  ("group of friends", "group of friends", 1), ("spiagge", "beach", 2), ("beaches", "beach", 2)] {
            XCTAssertEqual(PhotoQuery.parse(q, table: table).terms.map(\.labels), [[label]], q)
            XCTAssertEqual(PhotoQuery.parse(q, table: table).concepts, [entry], q)
        }
        // Photos carry English labels: an Italian query finds them as exact hits, without vectors.
        let photos = [PhotoEntry(id: "a", path: "a.jpg", taken: "2020-01-01T10:00:00", kind: "photo", tags: [PhotoTag(t: "beach", s: 0.8)],
                                 colors: ["red"], flags: ["landscape"]),
                      PhotoEntry(id: "b", path: "b.jpg", taken: "2021-01-01T10:00:00", kind: "photo", colors: ["light blue"])]
        let idx = PhotoSearchIndex(photos: photos, vectors: nil, vocab: vocab.entries, vocabVectors: nil, dim: 4)
        let ids = { (q: String) in idx.search(q, library: PhotoLibraryState()).map { photos[$0.index].id } }
        XCTAssertEqual(ids("spiaggia rossa"), ["a"])
        XCTAssertEqual(ids("beach red"), ["a"])
        XCTAssertEqual(ids("paesaggio"), ["a"])
        XCTAssertEqual(ids("azzurro"), ["b"])
        XCTAssertEqual(ids("light blue"), ["b"])
    }

    func testAnOlderItalianManifestIsStillFoundByItsItalianLabels() {
        let photos = [PhotoEntry(id: "a", path: "a.jpg", taken: "2020-01-01T10:00:00", kind: "photo", tags: [PhotoTag(t: "spiaggia", s: 0.8)],
                                 colors: ["rosso"], flags: ["paesaggio"])]
        let idx = PhotoSearchIndex(photos: photos, vectors: nil, vocab: [], vocabVectors: nil, dim: 4)
        for q in ["spiaggia", "rosso", "paesaggio"] {
            XCTAssertEqual(idx.search(q, library: PhotoLibraryState()).map { photos[$0.index].id }, ["a"], q)
        }
    }

    func testExactHitsRankBeforeVectorOnlyMatches() throws {
        let f = try Self.fixture()
        let idx = Self.index(f)
        let r = idx.search("auto rossa", library: f.library)
        XCTAssertEqual(r.map { idx.photos[$0.index].id }, ["p6", "p4"])
        XCTAssertGreaterThanOrEqual(r[0].score, 2)
        XCTAssertLessThan(r[1].score, 2)
    }

    func testLabelsWithoutVocabularyOrVectors() throws {
        let f = try Self.fixture()
        let photos = Self.index(f).photos
        let idx = PhotoSearchIndex(photos: photos, vectors: nil, vocab: [], vocabVectors: nil, dim: 4)
        XCTAssertEqual(idx.search("rosse", library: f.library).map { idx.photos[$0.index].id }, ["p6", "p2", "p5"])
        XCTAssertEqual(idx.search("red", library: f.library).map { idx.photos[$0.index].id }, ["p6", "p2", "p5"])
        XCTAssertEqual(idx.search("dog", library: f.library).map { idx.photos[$0.index].id }, ["p4"])
    }

    func testHalfFloats() {
        XCTAssertEqual(Half.float(0x0000), 0)
        XCTAssertEqual(Half.float(0x3C00), 1)
        XCTAssertEqual(Half.float(0xC000), -2)
        XCTAssertEqual(Half.float(0x7BFF), 65504)
        XCTAssertEqual(Half.float(0x0001), Float(5.9604645e-8), accuracy: 1e-12)
        XCTAssertEqual(Half.float(0x7C00), .infinity)
        XCTAssertTrue(Half.float(0x7E00).isNaN)
        let data = Data([0x00, 0x3C, 0x00, 0xC0])
        XCTAssertEqual(Half.decode(data), [1, -2])
    }

    func testLargeLibraryIsQuick() {
        let n = 2000, dim = 512
        var rng = SystemRandomNumberGenerator()
        let photos = (0..<n).map { PhotoEntry(id: "id\($0)", path: "p", taken: "2020-01-01T00:00:00", kind: "photo") }
        let vectors = (0..<(n * dim)).map { _ in Float.random(in: -0.05...0.05, using: &rng) }
        let vocab = [PhotoVocabEntry(it: ["barca"], en: ["boat"], prompt: "a photo of a boat")]
        let idx = PhotoSearchIndex(photos: photos, vectors: vectors, vocab: vocab,
                                   vocabVectors: (0..<dim).map { $0 == 0 ? 1 : 0 }, dim: dim, conceptMin: 0.2)
        let start = Date()
        _ = idx.search("barca", library: PhotoLibraryState())
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}
