import Foundation
import XCTest
@testable import NowfrogCore

/// A command as the Worker queues it; `args` is JSON text.
func command(_ type: String, _ args: String = "{}", id: String = UUID().uuidString) -> ClaudeCommand {
    let value = try! JSONDecoder().decode(JSONValue.self, from: Data(args.utf8))
    return ClaudeCommand(id: id, type: type, args: value, summary: "Test \(type)", addedAt: "2026-12-10T09:00:00.123Z")
}

/// Every section store in a temp folder, sharing one clock and the Europe/Rome calendar, plus the applier over them.
struct CommandEnv {
    let root: URL
    let clock: TestClock
    let cal: Calendar
    let reminders: ReminderStore
    let calendar: CalendarStore
    let counters: CounterStore
    let subscriptions: SubscriptionStore
    let finance: FinanceStore
    let notes: NotesStore
    let voiceMemos: VoiceMemoStore
    let wardrobe: WardrobeStore
    let inventory: PossessionStore
    let rss: RSSStore
    let saved: SavedStore
    let photos: PhotoLibraryStore
    let games: GamesStore
    let sender: FakePhotoSender
    let trash: FakeTrash
    let web: MockTransport
    let music: FakeMusic
    let applier: ClaudeCommandApplier

    var stores: ClaudeCommandStores {
        ClaudeCommandStores(reminders: reminders, calendar: calendar, counters: counters, subscriptions: subscriptions,
                            finance: finance, notes: notes, voiceMemos: voiceMemos, wardrobe: wardrobe, rss: rss, saved: saved,
                            photos: photos, photoSender: sender, photoDeleter: deleter, photoSaver: sender, games: games,
                            music: music, inventory: inventory)
    }

    var deleter: PhotoDeleter { PhotoDeleter(store: photos, trash: trash) { "x/\($0).jpg" } }

    var ledgerDirectory: URL { root.appendingPathComponent("State", isDirectory: true) }

    /// A second applier over the same stores and ledger (a relaunch).
    func relaunchedApplier() -> ClaudeCommandApplier {
        ClaudeCommandApplier(ledgerDirectory: ledgerDirectory, stores: stores, calendar: cal, now: clock.closure)
    }

    /// Applies one command and returns its result.
    func apply(_ c: ClaudeCommand) async -> ClaudeCommandResult {
        await applier.apply([c]).results[0]
    }

    /// Applies one command that must succeed.
    @discardableResult
    func applied(_ c: ClaudeCommand, file: StaticString = #filePath, line: UInt = #line) async -> ClaudeCommandResult {
        let r = await apply(c)
        XCTAssertEqual(r.status, .applied, "\(c.type): \(r.message ?? "")", file: file, line: line)
        return r
    }
}

/// An RSS feed the mock web serves at https://f.example/rss (articles https://f.example/1…).
let commandFeedXML = """
<rss version="2.0"><channel><title>Frog Feed</title><link>https://f.example/</link>\
<item><guid>1</guid><title>One</title><link>https://f.example/1</link><pubDate>Tue, 08 Dec 2026 10:00:00 +0000</pubDate></item>\
<item><guid>2</guid><title>Two</title><link>https://f.example/2</link><pubDate>Tue, 08 Dec 2026 11:00:00 +0000</pubDate></item>\
</channel></rss>
"""

func makeCommandEnv(_ test: XCTestCase) throws -> CommandEnv {
    let root = try makeTempDir(test)
    let cal = calendar()
    let clock = TestClock(at(2026, 12, 10, 10))
    let now = clock.closure
    let docs = root.appendingPathComponent("Documents", isDirectory: true)
    let web = MockTransport { req in
        req.url.absoluteString == "https://f.example/rss"
            ? HTTPResponse(status: 200, headers: ["Content-Type": "application/rss+xml"], body: Data(commandFeedXML.utf8))
            : HTTPResponse(status: 404)
    }
    let reminders = ReminderStore(directory: docs.appendingPathComponent("Reminders"), now: now, calendar: cal)
    let events = CalendarStore(directory: docs.appendingPathComponent("Calendar"), now: now, calendar: cal)
    let counters = CounterStore(directory: docs.appendingPathComponent("Counters"), now: now, calendar: cal)
    let subs = SubscriptionStore(directory: docs.appendingPathComponent("Subscriptions"), now: now, calendar: cal)
    let finance = FinanceStore(directory: docs.appendingPathComponent("Finance"), now: now, calendar: cal)
    let notes = NotesStore(directory: docs.appendingPathComponent("Notes"), now: now)
    let memos = VoiceMemoStore(directory: docs.appendingPathComponent("Voice Memos"), now: now, fileDate: { _ in at(2026, 1, 2, 3) })
    let wardrobe = WardrobeStore(directory: docs.appendingPathComponent("Wardrobe"), now: now, calendar: cal)
    let inventory = PossessionStore(directory: docs.appendingPathComponent("Inventory"), now: now)
    let rss = RSSStore(directory: docs.appendingPathComponent("RSS"), cacheDirectory: root.appendingPathComponent("Cache/rss"),
                       transport: web, now: now)
    let saved = SavedStore(directory: docs.appendingPathComponent("Saved"))
    let photos = PhotoLibraryStore(directory: docs.appendingPathComponent("Photos"))
    let state = JSONFileStore(directory: root.appendingPathComponent("GamesState"))
    let games = GamesStore(mirrors: MirrorStore(store: state), queue: SyncQueue(store: state),
                           activityDirectory: docs.appendingPathComponent("Games"),
                           filesDirectory: root.appendingPathComponent("games-files"), now: now, calendar: cal)
    let sender = FakePhotoSender()
    let trash = FakeTrash()
    let music = FakeMusic()
    let stores = ClaudeCommandStores(reminders: reminders, calendar: events, counters: counters, subscriptions: subs,
                                     finance: finance, notes: notes, voiceMemos: memos, wardrobe: wardrobe, rss: rss, saved: saved,
                                     photos: photos, photoSender: sender,
                                     photoDeleter: PhotoDeleter(store: photos, trash: trash) { "x/\($0).jpg" }, photoSaver: sender,
                                     games: games, music: music, inventory: inventory)
    let applier = ClaudeCommandApplier(ledgerDirectory: root.appendingPathComponent("State", isDirectory: true),
                                       stores: stores, calendar: cal, now: now)
    return CommandEnv(root: root, clock: clock, cal: cal, reminders: reminders, calendar: events, counters: counters,
                      subscriptions: subs, finance: finance, notes: notes, voiceMemos: memos, wardrobe: wardrobe, inventory: inventory, rss: rss,
                      saved: saved, photos: photos, games: games, sender: sender, trash: trash, web: web, music: music,
                      applier: applier)
}

/// XCTUnwrap for values read with `await` (XCTUnwrap's autoclosure cannot await).
func unwrapped<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
