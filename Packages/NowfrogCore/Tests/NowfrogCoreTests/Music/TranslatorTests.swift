import XCTest
@testable import NowfrogCore

/// SF `i18n/translate.test.ts`, `language.test.ts`, `dictionaries.test.ts`.
final class TranslatorTests: XCTestCase {
    let brani: [String: SFMessage] = ["n": .plural(["one": "{count} brano", "other": "{count} brani"])]
    let songs: [String: SFMessage] = ["n": .plural(["one": "{count} song", "other": "{count} songs"])]

    func testParams() {
        XCTAssertEqual(SFTranslator(messages: ["a": .text("Ciao {name}")], locale: "it-IT").t("a", ["name": "Ada"]), "Ciao Ada")
    }
    func testMissingParam() {
        XCTAssertEqual(SFTranslator(messages: ["a": .text("Ciao {name}")], locale: "it-IT").t("a"), "Ciao {name}")
    }
    func testValueWithBracesNotReinterpolated() {
        XCTAssertEqual(SFTranslator(messages: ["x": .text("{a} {b}")], locale: "it-IT").t("x", ["a": "{b}", "b": "B"]), "{b} B")
    }
    func testPlurals() {
        let tIt = SFTranslator(messages: brani, locale: "it-IT")
        XCTAssertEqual(tIt.t("n", ["count": 1]), "1 brano")
        XCTAssertEqual(tIt.t("n", ["count": 0]), "0 brani")
        XCTAssertEqual(SFTranslator(messages: songs, locale: "en-US").t("n", ["count": 1]), "1 song")
    }
    func testNumbersFormattedForLanguage() {
        XCTAssertEqual(SFTranslator(messages: brani, locale: "it-IT").t("n", ["count": 15000]), "15.000 brani")
        XCTAssertEqual(SFTranslator(messages: songs, locale: "en-US").t("n", ["count": 15000]), "15,000 songs")
        XCTAssertEqual(SFTranslator(messages: brani, locale: "it-IT").t("n", ["count": 1_000_000]), "1.000.000 brani")
    }
    func testUnknownKey() { XCTAssertEqual(SFTranslator(messages: brani, locale: "it-IT").t("nessuna.chiave"), "nessuna.chiave") }

    func testResolveLanguage() {
        func r(_ tags: [String]) -> String { let x = SFLanguage.resolve(tags); return "\(x.language.rawValue) \(x.locale)" }
        XCTAssertEqual(r(["it-IT"]), "it it-IT")
        XCTAssertEqual(r(["en-GB", "it-IT"]), "en en-GB")
        XCTAssertEqual(r(["de-DE", "it-IT"]), "it it-IT")
        XCTAssertEqual(r(["de-DE"]), "en en-US")
        XCTAssertEqual(r([]), "en en-US")
        XCTAssertEqual(r(["it_IT"]), "it it-IT")
        XCTAssertEqual(r(["", "zh-Hans-CN"]), "en en-US")
        XCTAssertEqual(r(["en-!!"]), "en en-US")
        XCTAssertEqual(r(["IT-it"]), "it it-IT")
        XCTAssertEqual(r(["en"]), "en en")
    }

    func testDictionariesSameKeysAndPlaceholders() {
        let it = SFMessages.it, en = SFMessages.en
        XCTAssertEqual(it.count, 806)
        XCTAssertEqual(Set(it.keys), Set(en.keys))
        func placeholders(_ m: SFMessage) -> Set<String> {
            let texts: [String]
            switch m { case .text(let s): texts = [s]; case .plural(let p): texts = Array(p.values) }
            var out = Set<String>()
            for s in texts {
                var rest = Substring(s)
                while let o = rest.firstIndex(of: "{"), let c = rest[o...].firstIndex(of: "}") {
                    out.insert(String(rest[rest.index(after: o)..<c])); rest = rest[rest.index(after: c)...]
                }
            }
            return out
        }
        for (k, m) in it {
            guard let e = en[k] else { continue }
            XCTAssertEqual(placeholders(m), placeholders(e), k)
            switch (m, e) { case (.text, .text), (.plural, .plural): break; default: XCTFail("type differs: \(k)") }
        }
    }

    func testRealKeys() {
        let it = SFTranslator(language: .it, locale: "it-IT")
        XCTAssertEqual(it.t("common.trackCount", ["count": 3]), "3 brani")
        XCTAssertEqual(it.t("common.cancel"), "Annulla")
        XCTAssertEqual(SFTranslator(language: .en, locale: "en-US").t("common.cancel"), "Cancel")
    }
}
