import XCTest
@testable import NowfrogCore

final class ShareTargetsTests: XCTestCase {
    func testGamesAskForTheGameAndWhatTheFileBecomes() throws {
        let file = try XCTUnwrap(ShareTargets.spec(.games, kind: .gameSave))
        XCTAssertEqual(file.roles, [.save])
        XCTAssertTrue(file.required)
        XCTAssertTrue(file.allowsNew)
        XCTAssertEqual(file.newTitle, "New game…")
        for kind in [ShareItemKind.other, .pdf, .video, .audio, .csv, .ofx, .epub, .opml] {
            XCTAssertEqual(ShareTargets.spec(.games, kind: kind)?.roles, [.save], "\(kind) becomes a save")
        }
        XCTAssertEqual(ShareTargets.spec(.games, kind: .image)?.roles, [.screenshot, .cover])
        XCTAssertNil(ShareTargets.spec(.games, kind: .url))
        XCTAssertNil(ShareTargets.spec(.games, kind: .text))
    }

    func testOtherDestinationsWithAnItem() {
        XCTAssertEqual(ShareTargets.spec(.notes, kind: .pdf)?.roles, [.attachment])
        XCTAssertEqual(ShareTargets.spec(.notes, kind: .pdf)?.required, false, "no note picked: a new one")
        XCTAssertEqual(ShareTargets.spec(.wardrobe, kind: .image)?.required, false, "no item picked: a new item")
        XCTAssertEqual(ShareTargets.spec(.wardrobe, kind: .image)?.allowsNew, false)
        XCTAssertEqual(ShareTargets.spec(.shop, kind: .image)?.roles, [.photo])
        XCTAssertEqual(ShareTargets.spec(.books, kind: .image)?.roles, [.cover])
        XCTAssertEqual(ShareTargets.spec(.movies, kind: .image)?.allowsNew, false, "a film comes from TMDB, not from a name")
        XCTAssertEqual(ShareTargets.spec(.tvShows, kind: .image)?.roles, [.screenshot])
        // destinations that take the file as it is
        XCTAssertNil(ShareTargets.spec(.books, kind: .epub))
        XCTAssertNil(ShareTargets.spec(.shop, kind: .url))
        XCTAssertNil(ShareTargets.spec(.saved, kind: .other))
        XCTAssertNil(ShareTargets.spec(.smileAI, kind: .image))
        XCTAssertNil(ShareTargets.spec(.rss, kind: .opml))
    }

    func testReadiness() {
        let game = ShareCatalog.Entry(id: "g1", title: "Zelda", detail: "Switch")
        XCTAssertFalse(ShareTargets.isReady(.games, kind: .gameSave, target: nil), "Send waits for the game")
        XCTAssertTrue(ShareTargets.isReady(.games, kind: .gameSave, target: .existing(game, role: .save)))
        XCTAssertTrue(ShareTargets.isReady(.games, kind: .gameSave, target: .new("Metroid", role: .save)))
        XCTAssertNil(ShareTarget.new("   ", role: .save), "a blank name is no game")
        XCTAssertFalse(ShareTargets.isReady(.games, kind: .gameSave, target: .existing(game, role: .cover)), "a save file is not a cover")
        XCTAssertTrue(ShareTargets.isReady(.games, kind: .image, target: .existing(game, role: .cover)))
        XCTAssertTrue(ShareTargets.isReady(.notes, kind: .pdf, target: nil))
        XCTAssertFalse(ShareTargets.isReady(.movies, kind: .image, target: .new("Dune", role: .screenshot)), "no new films by name")
        XCTAssertTrue(ShareTargets.isReady(.saved, kind: .image, target: nil))
        XCTAssertNil(ShareTargets.validated(.existing(game, role: .save), for: .saved, kind: .other))
    }

    func testReplacingASaveAsksFirst() {
        let withSave = ShareCatalog.Entry(id: "g1", title: "Zelda", hasFile: true)
        let without = ShareCatalog.Entry(id: "g2", title: "Mario")
        XCTAssertTrue(ShareTargets.needsReplaceConfirmation(.existing(withSave, role: .save), entry: withSave))
        XCTAssertFalse(ShareTargets.needsReplaceConfirmation(.existing(withSave, role: .save, replaceConfirmed: true), entry: withSave))
        XCTAssertFalse(ShareTargets.needsReplaceConfirmation(.existing(without, role: .save), entry: without))
        XCTAssertFalse(ShareTargets.needsReplaceConfirmation(.existing(withSave, role: .screenshot), entry: withSave))
        XCTAssertFalse(ShareTargets.needsReplaceConfirmation(.new("Zelda", role: .save)!, entry: nil))
    }

    func testCatalogSearchAndFile() throws {
        var catalog = ShareCatalog(updatedAt: Date(timeIntervalSince1970: 1_000), lists: [
            .games: [ShareCatalog.Entry(id: "1", title: "Pokémon Emerald", detail: "GBA", hasFile: true),
                     ShareCatalog.Entry(id: "2", title: "The Legend of Zelda", detail: "Switch", hasFile: false),
                     ShareCatalog.Entry(id: "3", title: "Pokemon Red", detail: "")],
        ])
        let games = catalog.entries(.games)
        XCTAssertEqual(ShareCatalog.search(games, "").map(\.id), ["1", "2", "3"])
        XCTAssertEqual(ShareCatalog.search(games, "pokemon").map(\.id), ["1", "3"], "accents and case do not matter")
        XCTAssertEqual(ShareCatalog.search(games, "poke gba").map(\.id), ["1"], "every word, title or detail")
        XCTAssertEqual(ShareCatalog.search(games, "switch").map(\.id), ["2"])
        XCTAssertNil(games[2].detail, "an empty detail is none")
        XCTAssertTrue(catalog.entries(.notes).isEmpty)
        catalog.set(.notes, [ShareCatalog.Entry(id: "n", title: "Ideas")])
        XCTAssertEqual(catalog.entry(.notes, id: "n")?.title, "Ideas")

        let dir = try makeTempDir(self)
        XCTAssertNil(ShareCatalog.load(from: dir))
        try catalog.write(to: dir)
        XCTAssertEqual(ShareCatalog.load(from: dir), catalog)
    }

    func testTheJournalIsNeverADestination() {
        XCTAssertFalse(ShareDestination.allCases.contains { $0.section == .journal })
        XCTAssertNil(ShareDestination(rawValue: "journal"))
        XCTAssertNil(ShareDestination(rawValue: "diary"))
    }
}

final class ShareCatalogBuilderTests: XCTestCase {
    func testGamesSayWhichHaveASave() {
        var a = GameRecord.new(id: "a", title: "Zelda", nowMs: 1, today: "2026-12-13")
        a.platform = "Switch"
        a.saveFile = "Zelda (Switch).zip"
        let b = GameRecord.new(id: "b", title: "Advance Wars", nowMs: 1, today: "2026-12-13")
        let entries = ShareCatalogBuilder.games([a, b])
        XCTAssertEqual(entries.map(\.id), ["b", "a"], "by title")
        XCTAssertEqual(entries[1].detail, "Switch")
        XCTAssertTrue(entries[1].hasFile)
        XCTAssertFalse(entries[0].hasFile)
        XCTAssertNil(entries[0].detail)
    }

    func testLockedAndDeletedNotesAreNeverOffered() {
        func note(_ title: String, locked: Bool = false, deleted: Bool = false, modified: Double) -> Note {
            Note(id: UUID(), title: title, preview: "", folder: nil, createdAt: Date(timeIntervalSince1970: 0),
                 modifiedAt: Date(timeIntervalSince1970: modified), pinned: false, locked: locked,
                 deletedAt: deleted ? Date() : nil, fileBase: title, attachmentCount: 0, hasChecklist: false)
        }
        let entries = ShareCatalogBuilder.notes([note("Old", modified: 1), note("Secret", locked: true, modified: 3),
                                                 note("Gone", deleted: true, modified: 4), note("New", modified: 2)])
        XCTAssertEqual(entries.map(\.title), ["New", "Old"], "most recent first, no locked or deleted note")
    }

    func testWardrobeAndShopLeaveOutWhatIsPutAway() {
        var archived = WardrobeItem(name: "Old coat", category: .outerwear)
        archived.archived = true
        let shirt = WardrobeItem(name: "Shirt", category: .tops)
        XCTAssertEqual(ShareCatalogBuilder.wardrobe([archived, shirt]).map(\.title), ["Shirt"])
        XCTAssertEqual(ShareCatalogBuilder.wardrobe([shirt]).first?.detail, "Tops")

        let items = [ShopItem(id: 1, title: "Lamp"), ShopItem(id: 2, title: "Sold", trashedAt: "2026-01-01"),
                     ShopItem(id: 3, title: "Merged", mergedAt: "2026-01-01"), ShopItem(id: 4, title: "Lego")]
        XCTAssertEqual(ShareCatalogBuilder.shop(items).map(\.id), ["4", "1"], "newest first")
    }

    func testBooksWithAuthors() {
        var b = Book(id: "b1")
        b.title = "Dune"
        b.authors = ["Frank Herbert"]
        XCTAssertEqual(ShareCatalogBuilder.books([b, Book(id: "")]).map(\.detail), ["Frank Herbert"])
    }
}
