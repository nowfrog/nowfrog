import Foundation
import XCTest
@testable import NowfrogCore

final class ClaudeCommandWardrobeRSSTests: XCTestCase {
    // MARK: Wardrobe

    func testWardrobeItemCommands() async throws {
        let env = try makeCommandEnv(self)
        let id = UUID()
        await env.applied(command("wardrobe.item_create", """
            {"itemId":"\(id)","name":"White shirt","category":"Tops","subcategory":"Shirt","colors":["White"],"seasons":["spring","summer"],
             "brand":"Uniqlo","size":"M","price":"29.90","currency":"eur","purchaseDay":"2026-03-02","store":"Milano","notes":"linen",
             "tags":["#work"],"wearsBeforeWash":3}
            """))
        var item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertEqual(item.name, "White shirt")
        XCTAssertEqual(item.category, .tops)
        XCTAssertEqual(item.subcategory, "Shirt")
        XCTAssertEqual(item.colors, ["white"])
        XCTAssertEqual(item.seasons, [.spring, .summer])
        XCTAssertEqual(item.price, Decimal(string: "29.90"))
        XCTAssertEqual(item.currency, "EUR")
        XCTAssertEqual(item.purchaseDate, EventDay(2026, 3, 2))
        XCTAssertEqual(item.tags, ["work"])
        XCTAssertEqual(item.wearsBeforeWash, 1, "an old command's wearsBeforeWash is ignored")
        XCTAssertNil(item.displayPhoto)

        await env.applied(command("wardrobe.item_update", #"{"itemId":"\#(id)","name":"Linen shirt","size":"L"}"#))
        item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertEqual(item.name, "Linen shirt")
        XCTAssertEqual(item.size, "L")
        XCTAssertEqual(item.brand, "Uniqlo", "absent fields stay")

        await env.applied(command("wardrobe.item_favorite", #"{"itemId":"\#(id)","favorite":true}"#))
        await env.applied(command("wardrobe.item_archive", #"{"itemId":"\#(id)","archived":true}"#))
        item = try unwrapped(await env.wardrobe.snapshot().item(id))
        XCTAssertTrue(item.favorite)
        XCTAssertTrue(item.archived)

        await env.applied(command("wardrobe.item_delete", #"{"itemId":"\#(id)"}"#))
        let gone = await env.wardrobe.snapshot().item(id)
        XCTAssertNil(gone)
    }

    func testWardrobeItemCreateNeedsNoName() async throws {
        let env = try makeCommandEnv(self)
        let tee = UUID(), hoodie = UUID(), bare = UUID()
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(tee)","category":"tops","subcategory":"t-shirt"}"#))
        let t = try unwrapped(await env.wardrobe.snapshot().item(tee))
        XCTAssertEqual(t.subcategory, "T-shirt")
        XCTAssertEqual(t.displayTitle, "T-shirt")
        // From an older Worker: only a name; the type it mentions is picked.
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(hoodie)","name":"Grey hoodie","category":"tops"}"#))
        let h = try unwrapped(await env.wardrobe.snapshot().item(hoodie))
        XCTAssertEqual(h.subcategory, "Hoodie")
        XCTAssertEqual(h.name, "Grey hoodie")
        XCTAssertEqual(h.displayTitle, "Hoodie")
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(bare)","category":"shoes"}"#))
        let b = try unwrapped(await env.wardrobe.snapshot().item(bare))
        XCTAssertEqual(b.displayTitle, "Shoes")
        let noCategory = await env.apply(command("wardrobe.item_create", #"{"itemId":"\#(UUID())","name":"x"}"#))
        XCTAssertEqual(noCategory.status, .failed)
    }

    func testWardrobeLooks() async throws {
        let env = try makeCommandEnv(self)
        let shirt = UUID(), jeans = UUID(), look = UUID()
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(shirt)","name":"Shirt","category":"tops"}"#))
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(jeans)","name":"Jeans","category":"bottoms"}"#))
        await env.applied(command("wardrobe.look_create", #"{"lookId":"\#(look)","name":"Office","itemIds":["\#(shirt)","\#(jeans)"],"seasons":["winter"],"tags":["work"]}"#))
        var l = try unwrapped(await env.wardrobe.snapshot().look(look))
        XCTAssertEqual(l.name, "Office")
        XCTAssertEqual(Set(l.itemIds), [shirt, jeans])
        XCTAssertEqual(l.seasons, [.winter])
        let noItems = await env.apply(command("wardrobe.look_create", #"{"lookId":"\#(UUID())","name":"x","itemIds":["\#(UUID())"]}"#))
        XCTAssertEqual(noItems.status, .failed)

        await env.applied(command("wardrobe.look_favorite", #"{"lookId":"\#(look)","favorite":true}"#))
        l = try unwrapped(await env.wardrobe.snapshot().look(look))
        XCTAssertTrue(l.favorite)

        await env.applied(command("wardrobe.look_delete", #"{"lookId":"\#(look)"}"#))
        let gone = await env.wardrobe.snapshot().look(look)
        XCTAssertNil(gone)
    }

    /// Wears and laundry are no longer tracked: commands queued before (or sent by an old Worker) are acknowledged
    /// with a note and change nothing, whatever their arguments.
    func testRetiredWearAndLaundryCommandsAreIgnored() async throws {
        let env = try makeCommandEnv(self)
        let shirt = UUID(), look = UUID()
        await env.applied(command("wardrobe.item_create", #"{"itemId":"\#(shirt)","name":"Shirt","category":"tops"}"#))
        await env.applied(command("wardrobe.look_create", #"{"lookId":"\#(look)","name":"Office","itemIds":["\#(shirt)"]}"#))
        let before = await env.wardrobe.snapshot()
        let old = [
            command("wardrobe.wear", #"{"wearId":"\#(UUID())","lookId":"\#(look)","note":"meeting"}"#),
            command("wardrobe.wear", #"{"wearId":"\#(UUID())","itemIds":["\#(shirt)"],"day":"2026-12-08"}"#),
            command("wardrobe.wear_delete", #"{"wearId":"\#(UUID())"}"#),
            command("wardrobe.laundry", #"{"itemIds":["\#(shirt)"],"state":"dirty"}"#),
            command("wardrobe.laundry", #"{"itemIds":["\#(UUID())"],"state":"washing"}"#),
            command("wardrobe.laundry", "{}"),
            command("wardrobe.wear", "[1, 2]"),
        ]
        for c in old {
            let r = await env.applied(c)
            XCTAssertEqual(r.message, ClaudeCommandHandlers.retiredWardrobeNote)
        }
        let after = await env.wardrobe.snapshot()
        XCTAssertEqual(after, before)
        XCTAssertEqual(after.item(shirt)?.laundry, .clean)
        XCTAssertFalse(FileManager.default.fileExists(atPath: env.wardrobe.directory.appendingPathComponent(WardrobeStore.wornFileName).path))
    }

    // MARK: RSS

    private func subscribed(_ env: CommandEnv) async throws -> RSSFeed {
        try await env.rss.addFeed(url: "https://f.example/rss", folder: nil)
    }

    func testRSSReadStateByLink() async throws {
        let env = try makeCommandEnv(self)
        let feed = try await subscribed(env)
        await env.applied(command("rss.set_read", #"{"links":["https://f.example/1"],"read":true}"#))
        var unread = await env.rss.unreadCount(.feed(feed.id))
        XCTAssertEqual(unread, 1)
        let missing = await env.apply(command("rss.set_read", #"{"links":["https://elsewhere.example/x"],"read":true}"#))
        XCTAssertEqual(missing.status, .failed)

        await env.applied(command("rss.mark_all_read", #"{"feedUrl":"https://f.example/rss"}"#))
        unread = await env.rss.unreadCount(.all)
        XCTAssertEqual(unread, 0)
        await env.applied(command("rss.set_read", #"{"links":["https://f.example/1","https://f.example/2"],"read":false}"#))
        await env.applied(command("rss.mark_all_read"))
        unread = await env.rss.unreadCount(.all)
        XCTAssertEqual(unread, 0)

        await env.applied(command("rss.star", #"{"link":"https://f.example/2","starred":true}"#))
        let starred = await env.rss.articles(.starred).map(\.title)
        XCTAssertEqual(starred, ["Two"])
    }

    func testRSSFeedsAndFolders() async throws {
        let env = try makeCommandEnv(self)
        let feed = try await subscribed(env)
        await env.applied(command("rss.folder_create", #"{"name":"Tech"}"#))
        await env.applied(command("rss.feed_update", #"{"feedUrl":"https://f.example/rss","title":"Frogs","folder":"Tech"}"#))
        var subs = await env.rss.subscriptions()
        XCTAssertEqual(subs.feed(feed.id)?.title, "Frogs")
        XCTAssertEqual(subs.feed(feed.id)?.folder, "Tech")
        await env.applied(command("rss.folder_rename", #"{"name":"Tech","newName":"Reading"}"#))
        subs = await env.rss.subscriptions()
        XCTAssertEqual(subs.feed(feed.id)?.folder, "Reading")
        await env.applied(command("rss.feed_update", #"{"feedUrl":"https://f.example/rss","folder":""}"#))
        subs = await env.rss.subscriptions()
        XCTAssertNil(subs.feed(feed.id)?.folder, "\"\": top level")
        await env.applied(command("rss.folder_delete", #"{"name":"Reading"}"#))
        subs = await env.rss.subscriptions()
        XCTAssertEqual(subs.folders, [])

        let unknown = await env.apply(command("rss.unsubscribe", #"{"feedUrl":"https://nope.example/rss"}"#))
        XCTAssertEqual(unknown.status, .failed)
        await env.applied(command("rss.unsubscribe", #"{"feedUrl":"https://f.example/rss"}"#))
        subs = await env.rss.subscriptions()
        XCTAssertTrue(subs.feeds.isEmpty)
    }
}
