import XCTest
@testable import NowfrogCore

final class WardrobeTypesTests: XCTestCase {
    private func item(_ type: String?, _ category: WardrobeCategory = .tops, name: String = "", brand: String? = nil,
                      colors: [String] = []) -> WardrobeItem {
        var i = WardrobeItem(name: name, category: category)
        i.subcategory = type
        i.brand = brand
        i.colors = colors
        return i
    }

    // MARK: Catalogue

    func testEveryKnownCategoryHasTypesWithoutDuplicates() {
        for category in WardrobeCategory.known {
            let types = WardrobeTypes.builtIn(category)
            XCTAssertFalse(types.isEmpty, category.rawValue)
            XCTAssertEqual(Set(types.map { $0.lowercased() }).count, types.count, "duplicates in \(category.rawValue)")
            for t in types {
                XCTAssertEqual(t, t.trimmingCharacters(in: .whitespacesAndNewlines), t)
                XCTAssertFalse(t.isEmpty)
            }
        }
        XCTAssertEqual(Set(WardrobeTypes.catalogue.keys), Set(WardrobeCategory.known), "no list for a category the editor doesn't offer")
        XCTAssertEqual(WardrobeTypes.builtIn(.tops).prefix(3), ["T-shirt", "Long-sleeve", "Shirt"])
        XCTAssertEqual(WardrobeTypes.builtIn(WardrobeCategory(rawValue: "kimono")), [], "a hand-written category has none")
    }

    func testOptionsAddCustomTypesInUseOnce() {
        let items = [item("Henley"), item("henley"), item("Rugby shirt"), item("t-shirt"), item("Kilt", .bottoms), item(nil)]
        let options = WardrobeTypes.options(for: .tops, items: items)
        XCTAssertEqual(Array(options.prefix(WardrobeTypes.builtIn(.tops).count)), WardrobeTypes.builtIn(.tops))
        XCTAssertEqual(Array(options.dropFirst(WardrobeTypes.builtIn(.tops).count)), ["Henley", "Rugby shirt"],
                       "custom types most used first, each once; built-in ones not repeated in another case")
        XCTAssertFalse(options.contains("Kilt"), "another category's custom type")
        XCTAssertEqual(WardrobeTypes.options(for: WardrobeCategory(rawValue: "kimono"),
                                             items: [item("Yukata", WardrobeCategory(rawValue: "kimono"))]), ["Yukata"])
    }

    // MARK: Default type

    func testDefaultTypeIsTheMostUsedElseTheFirst() {
        XCTAssertEqual(WardrobeTypes.defaultType(for: .tops, items: []), "T-shirt")
        XCTAssertEqual(WardrobeTypes.defaultType(for: .shoes, items: []), "Sneakers")
        let items = [item("Polo"), item("polo"), item("Shirt"), item("Hoodie"), item("Boots", .shoes), item(nil), item("  ")]
        XCTAssertEqual(WardrobeTypes.defaultType(for: .tops, items: items), "Polo", "most used, in the catalogue's spelling")
        XCTAssertEqual(WardrobeTypes.defaultType(for: .shoes, items: items), "Boots")
        XCTAssertEqual(WardrobeTypes.defaultType(for: .tops, items: [item("Hoodie"), item("Shirt")]), "Shirt",
                       "a tie goes to the catalogue's order")
        XCTAssertEqual(WardrobeTypes.defaultType(for: .tops, items: [item("Henley"), item("Henley"), item("Shirt")]), "Henley",
                       "a custom type can be the most used")
        XCTAssertNil(WardrobeTypes.defaultType(for: WardrobeCategory(rawValue: "kimono"), items: []))
    }

    func testCanonicalSpellingAndInference() {
        XCTAssertEqual(WardrobeTypes.canonical(" t-SHIRT ", in: .tops), "T-shirt")
        XCTAssertEqual(WardrobeTypes.canonical("henley", in: .tops, items: [item("Henley")]), "Henley")
        XCTAssertEqual(WardrobeTypes.canonical("Rugby shirt", in: .tops), "Rugby shirt", "unknown types are kept as custom")
        XCTAssertNil(WardrobeTypes.canonical("  ", in: .tops))
        XCTAssertEqual(WardrobeTypes.infer(from: "Grey hoodie", in: .tops), "Hoodie")
        XCTAssertEqual(WardrobeTypes.infer(from: "Blue Jeans", in: .bottoms), "Jeans")
        XCTAssertEqual(WardrobeTypes.infer(from: "Old denim jacket", in: .outerwear), "Denim jacket", "the longest")
        XCTAssertEqual(WardrobeTypes.infer(from: "white t-shirt", in: .tops), "T-shirt")
        XCTAssertNil(WardrobeTypes.infer(from: "Something", in: .tops))
        XCTAssertNil(WardrobeTypes.infer(from: "Shirtless", in: .tops), "whole words only")
    }

    // MARK: Display

    func testTitleIsTheTypeElseTheOldNameElseTheCategory() {
        XCTAssertEqual(item("T-shirt", name: "T-shirt").displayTitle, "T-shirt")
        XCTAssertEqual(item("Jacket", .outerwear, name: "My blue jacket").displayTitle, "Jacket", "the type wins over an old name")
        XCTAssertEqual(item(nil, .bottoms, name: "Blue jeans").displayTitle, "Blue jeans", "no type: the old name")
        XCTAssertEqual(item("  ", .bottoms, name: "Blue jeans").displayTitle, "Blue jeans")
        XCTAssertEqual(item(nil, .shoes, name: " ").displayTitle, "Shoes")
    }

    func testSubtitleIsBrandAndColourNeverTheType() {
        XCTAssertNil(item("T-shirt", name: "T-shirt").displaySubtitle, "nothing to add: no line, not the type again")
        XCTAssertEqual(item("T-shirt", brand: "Uniqlo").displaySubtitle, "Uniqlo")
        XCTAssertEqual(item("T-shirt", colors: ["navy", "white"]).displaySubtitle, "Navy, White")
        XCTAssertEqual(item("T-shirt", brand: "Uniqlo", colors: ["light blue"]).displaySubtitle, "Uniqlo · Light blue")
        XCTAssertNil(item("Polo", brand: "polo").displaySubtitle, "a brand spelled as the type is not repeated")
    }

    // MARK: Store, search, share

    func testStoreNamesByTypeAndKeepsHandWrittenNames() async throws {
        let dir = try makeTempDir(self)
        let store = WardrobeStore(directory: dir)
        var d = WardrobeItemDraft()
        d.category = .tops
        d.subcategory = "t-shirt"
        let a = try await store.createItem(d, photo: nil)
        XCTAssertEqual(a.subcategory, "T-shirt", "the catalogue's spelling")
        XCTAssertEqual(a.name, "T-shirt")

        // Another type: the automatic name follows it.
        var e = WardrobeItemDraft(a)
        e.subcategory = "Polo"
        try await store.updateItem(a.id, e)
        var now = try unwrapped(await store.snapshot().item(a.id))
        XCTAssertEqual(now.name, "Polo")

        // A custom type is spelled as the closet already has it.
        var c = WardrobeItemDraft()
        c.category = .tops
        c.subcategory = "Henley"
        _ = try await store.createItem(c, photo: nil)
        c.subcategory = "HENLEY"
        let h = try await store.createItem(c, photo: nil)
        XCTAssertEqual(h.subcategory, "Henley")

        // An old hand-written name stays in the file (searchable), the type is shown.
        var old = WardrobeItemDraft()
        old.name = "My blue jacket"
        old.category = .outerwear
        let j = try await store.createItem(old, photo: nil)
        var ej = WardrobeItemDraft(j)
        ej.subcategory = "Jacket"
        try await store.updateItem(j.id, ej)
        now = try unwrapped(await store.snapshot().item(j.id))
        XCTAssertEqual(now.name, "My blue jacket")
        XCTAssertEqual(now.displayTitle, "Jacket")

        // A photo's placeholder gives way to the first type.
        var p = WardrobeItemDraft()
        p.name = WardrobeItem.placeholderName
        p.category = .other
        let ph = try await store.createItem(p, photo: nil)
        XCTAssertEqual(ph.displayTitle, WardrobeItem.placeholderName)
        var ep = WardrobeItemDraft(ph)
        ep.category = .shoes
        ep.subcategory = "Boots"
        try await store.updateItem(ph.id, ep)
        now = try unwrapped(await store.snapshot().item(ph.id))
        XCTAssertEqual(now.name, "Boots")

        let snap = await store.snapshot()
        var f = WardrobeFilter()
        f.text = "blue jacket"
        XCTAssertEqual(WardrobeStats.filter(snap.items, f).map(\.id), [j.id], "search still finds the old name")
        let search = WardrobeSearch.items(snap).first { $0.id == "wardrobe:item:\(j.id.uuidString)" }
        XCTAssertEqual(search?.title, "Jacket")
        XCTAssertEqual(search?.subtitle, "")
        XCTAssertTrue(search?.body.contains("My blue jacket") ?? false)
        XCTAssertEqual(ShareCatalogBuilder.wardrobe(snap.items).first { $0.id == j.id.uuidString }?.title, "Jacket")
    }

    func testOldFilesWithOnlyANameStillDecode() throws {
        let json = #"{"id":"1A000000-0000-4000-8000-000000000001","name":"Blue jeans","category":"bottoms"}"#
        let i = try JSONFileStore.makeDecoder().decode(WardrobeItem.self, from: Data(json.utf8))
        XCTAssertEqual(i.name, "Blue jeans")
        XCTAssertNil(i.subcategory)
        XCTAssertEqual(i.displayTitle, "Blue jeans")
    }
}
