import XCTest
@testable import NowfrogCore

final class ShareMemoryTests: XCTestCase {
    private func route(_ kind: ShareItemKind) -> ShareRoute { ShareRouter.route(.file(kind: kind, filename: "a.\(kind.rawValue)")) }

    func testOnlyFilesAreRemembered() {
        // a link or a text goes where its content says (a film page to Movies, a feed to RSS, a to-do to Reminders)
        for kind in ShareItemKind.allCases {
            XCTAssertEqual(ShareMemory.applies(to: kind), kind != .url && kind != .text, "\(kind)")
        }
    }

    func testPreferredIsTheRememberedChoiceWhenTheItemTakesIt() {
        XCTAssertEqual(ShareMemory.preferred(route(.image), kind: .image, remembered: [.image: .saved]), .saved)
        XCTAssertEqual(ShareMemory.preferred(route(.image), kind: .image, remembered: [:]), .smileAI, "nothing remembered: the guess")
        XCTAssertEqual(ShareMemory.preferred(route(.image), kind: .image, remembered: [.image: .finance]), .smileAI,
                       "not an option for images: the guess")
        XCTAssertEqual(ShareMemory.preferred(route(.video), kind: .video, remembered: [.image: .saved]), .smileAI, "per kind")
        let web = ShareRouter.route(.link(URL(string: "https://example.com/a")!, title: nil))
        XCTAssertEqual(ShareMemory.preferred(web, kind: .url, remembered: [.url: .reminders]), .saved, "links keep the router's guess")
        XCTAssertNil(ShareMemory.preferred(.none, kind: .other, remembered: [.other: .saved]), "nothing nowfrog takes")
    }

    func testASendRemembersEachKindsLastChoice() {
        let picks: [ShareMemory.Pick] = [
            .init(kind: .image, route: route(.image), choice: .saved),
            .init(kind: .image, route: route(.image), choice: .exploreIT),
            .init(kind: .pdf, route: route(.pdf), choice: .saved),
            .init(kind: .url, route: ShareRouter.route(.link(URL(string: "https://example.com")!, title: nil)), choice: .reminders),
        ]
        let memory = ShareMemory.updated([.audio: .saved], with: picks)
        XCTAssertEqual(memory, [.image: .exploreIT, .pdf: .saved, .audio: .saved], "last pick per kind; links not kept; others untouched")
    }

    func testGoingBackToTheGuessForgetsTheChoice() {
        // the router stays in charge of the default once the owner is back to it
        let memory = ShareMemory.updated([.image: .saved, .pdf: .saved],
                                         with: [.init(kind: .image, route: route(.image), choice: .smileAI)])
        XCTAssertEqual(memory, [.pdf: .saved])
    }

    func testAChoiceTheItemDoesntTakeIsNotKept() {
        let memory = ShareMemory.updated([:], with: [.init(kind: .image, route: route(.image), choice: .finance)])
        XCTAssertEqual(memory, [:])
    }

    func testStoredInDefaults() throws {
        let suite = "nowfrog-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ShareMemory.load(from: defaults), [:])
        ShareMemory.save([.image: .saved, .epub: .saved], to: defaults)
        XCTAssertEqual(ShareMemory.load(from: defaults), [.image: .saved, .epub: .saved])
        ShareMemory.save([:], to: defaults)
        XCTAssertEqual(ShareMemory.load(from: defaults), [:])
        // unknown kinds or destinations (an older or newer build) are skipped, the rest is kept
        defaults.set(["image": "saved", "hologram": "saved", "pdf": "nowhere", "url": "saved"], forKey: ShareMemory.defaultsKey)
        XCTAssertEqual(ShareMemory.load(from: defaults), [.image: .saved])
        defaults.set("junk", forKey: ShareMemory.defaultsKey)
        XCTAssertEqual(ShareMemory.load(from: defaults), [:])
    }

    func testRememberWritesTheUpdatedMemory() throws {
        let suite = "nowfrog-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ShareMemory.remember([.init(kind: .image, route: route(.image), choice: .saved)], in: defaults)
        XCTAssertEqual(ShareMemory.load(from: defaults), [.image: .saved])
        ShareMemory.remember([.init(kind: .video, route: route(.video), choice: .saved)], in: defaults)
        XCTAssertEqual(ShareMemory.load(from: defaults), [.image: .saved, .video: .saved])
        ShareMemory.remember([], in: defaults)
        XCTAssertEqual(ShareMemory.load(from: defaults), [.image: .saved, .video: .saved], "an empty send changes nothing")
    }
}
