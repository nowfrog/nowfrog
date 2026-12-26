import Foundation
import Testing
@testable import NowfrogCore

/// The widgets' pictures outlive the files that name them: never removed while any entry of a week-long timeline can
/// still draw them; covers carried over from the file before when a half-loaded app builds empty lists; names that
/// read as one word; pictures decoded only with memory to spare.
@Suite struct WidgetPicturesTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 86_400

    /// A timeline made at t0 covers t0…t0+7 days and draws the pictures the files of t0 named. Every publish after it
    /// names other pictures (a track changed, the backlog moved on, the app was half loaded): at no moment of the
    /// week is any of the timeline's pictures prunable.
    @Test func aPictureAnyEntryOfTheWeekCanDrawIsNeverPruned() {
        let timeline: Set<String> = ["game-a.jpg", "movie-b.jpg", "movie-c-b.jpg", "track-d.jpg"]
        var ledger = WidgetPictureLedger()
        ledger.touch(timeline, at: t0)
        var onDisk = Array(timeline)
        // a publish every 7 minutes for the whole week, each naming a new track's artwork and none of the timeline's
        var t = t0
        var n = 0
        while t <= t0.addingTimeInterval(7 * day) {
            let current: Set<String> = ["track-\(n).jpg"]
            onDisk.append(contentsOf: current)
            ledger.touch(current, at: t)
            let gone = ledger.prunable(existing: onDisk, referenced: current, now: t)
            #expect(Set(gone).isDisjoint(with: timeline), "pruned \(gone) at +\(t.timeIntervalSince(t0) / 3600) h")
            if ledger.shouldPrune(now: t) {
                onDisk.removeAll { gone.contains($0) }
                ledger.pruned(remaining: onDisk, at: t)
            }
            t = t.addingTimeInterval(7 * 60)
            n += 1
        }
        #expect(timeline.isSubset(of: Set(onDisk)))
    }

    @Test func aPictureUnusedForLongerThanTheGraceGoesAndOneInUseNeverDoes() {
        var ledger = WidgetPictureLedger()
        ledger.touch(["old.jpg", "used.jpg"], at: t0)
        let later = t0.addingTimeInterval(WidgetPictureLedger.grace + 60)
        let gone = ledger.prunable(existing: ["old.jpg", "used.jpg", "notes.json"], referenced: ["used.jpg"], now: later)
        #expect(gone == ["old.jpg"])
        // just inside the grace: kept
        #expect(ledger.prunable(existing: ["old.jpg"], referenced: [], now: t0.addingTimeInterval(8 * day - 60)).isEmpty)
    }

    @Test func aPictureFromAnOlderBuildGetsTheWholeGrace() {
        var ledger = WidgetPictureLedger()
        ledger.adopt(existing: ["legacy.jpg", "sidecar.json"], at: t0)
        #expect(ledger.lastUsed.keys.sorted() == ["legacy.jpg"])
        #expect(ledger.prunable(existing: ["legacy.jpg"], referenced: [], now: t0.addingTimeInterval(7 * day)).isEmpty)
        // a file the ledger never saw is not pruned at all
        #expect(WidgetPictureLedger().prunable(existing: ["unknown.jpg"], referenced: [], now: t0).isEmpty)
    }

    @Test func pruningRunsAtMostOnceADay() {
        var ledger = WidgetPictureLedger()
        #expect(ledger.shouldPrune(now: t0))
        ledger.pruned(remaining: [], at: t0)
        #expect(!ledger.shouldPrune(now: t0.addingTimeInterval(23 * 3600)))
        #expect(ledger.shouldPrune(now: t0.addingTimeInterval(day)))
        // the clock went back
        #expect(ledger.shouldPrune(now: t0.addingTimeInterval(-60)))
    }

    @Test func theLedgerRoundTrips() throws {
        var ledger = WidgetPictureLedger()
        ledger.touch(["a.jpg"], at: t0)
        ledger.pruned(remaining: ["a.jpg"], at: t0)
        #expect(WidgetPictureLedger.decode(try ledger.encoded()) == ledger)
    }

    @Test func touchingNeverMovesALastUseBack() {
        var ledger = WidgetPictureLedger()
        ledger.touch(["a.jpg"], at: t0.addingTimeInterval(day))
        ledger.touch(["a.jpg"], at: t0)
        #expect(ledger.lastUsed["a.jpg"] == t0.addingTimeInterval(day))
    }

    // MARK: Carry-over

    @Test func emptyCoverListsKeepThePreviousFilesOthersTakeTheNewValue() {
        var before = WidgetSnapshot.empty(t0)
        before.games = [WidgetItem(id: "g", kind: .game, title: "Grand Theft Auto III", subtitle: "PC", image: "game-1.jpg",
                                   link: ItemRoute.game("g").string)]
        before.movie = WidgetItem(id: "1", kind: .movie, title: "Letters from Iwo Jima", subtitle: "2006", image: "movie-1.jpg",
                                  link: ItemRoute.movie(1, list: nil).string)
        before.reminders = [WidgetReminder(id: UUID(), title: "Call", due: nil, hasTime: false, flagged: false,
                                           link: "nowfrog://open/reminders")]
        let half = WidgetSnapshot.empty(t0.addingTimeInterval(60))
        let out = WidgetCarryOver.snapshot(half, previous: before, loaded: [])
        #expect(out.value.games == before.games)
        #expect(out.value.movie == before.movie)
        #expect(out.value.reminders.isEmpty)
        #expect(Set(out.kept) == ["games", "movie"])
        #expect(out.value.imageNames == ["game-1.jpg", "movie-1.jpg"])
        // with content, the new value always wins
        var full = half
        full.games = [WidgetItem(id: "h", kind: .game, title: "Hades", subtitle: "PC", link: ItemRoute.game("h").string)]
        #expect(WidgetCarryOver.snapshot(full, previous: before, loaded: []).value.games == full.games)
        #expect(WidgetCarryOver.snapshot(half, previous: nil, loaded: []).kept.isEmpty)
    }

    @Test func whatIsKeptStillGoesThroughThePrivacyFilter() {
        var before = WidgetSnapshot.empty(t0)
        before.games = [WidgetItem(id: "g", kind: .game, title: "Hades", subtitle: "PC", link: ItemRoute.game("g").string),
                        WidgetItem(id: "j", kind: .game, title: "Diary", subtitle: "", link: "nowfrog://open/journal")]
        let out = WidgetCarryOver.snapshot(WidgetSnapshot.empty(t0), previous: before, loaded: [])
        #expect(out.value.games.map(\.id) == ["g"])
    }

    @Test func theSidecarKeepsItsBacklogAndShelfToo() {
        var before = WidgetSidecar(generatedAt: t0)
        before.backlog = [WidgetItem(id: "1", kind: .movie, title: "Belle de jour", subtitle: "1967", image: "movie-3.jpg",
                                     link: ItemRoute.movie(3, list: nil).string)]
        let half = WidgetSidecar(generatedAt: t0.addingTimeInterval(60))
        let out = WidgetCarryOver.sidecar(half, previous: before, loaded: [])
        #expect(out.value.backlog == before.backlog)
        #expect(out.kept == ["backlog"])
    }

    /// Deleted in the app (the last game finished, a film watched): once its section has read its files the empty
    /// list is the truth and the item leaves the widgets, whatever state the app is in; only a section still loading
    /// keeps the file's.
    @Test func aDeletedItemLeavesTheWidgetsOnceItsSectionHasLoaded() {
        let game = WidgetItem(id: "g", kind: .game, title: "Grand Theft Auto III", subtitle: "PC", image: "game-1.jpg",
                              link: ItemRoute.game("g").string)
        let film = WidgetItem(id: "1", kind: .movie, title: "Letters from Iwo Jima", subtitle: "2006", image: "movie-1.jpg",
                              link: ItemRoute.movie(1, list: nil).string)
        var before = WidgetSnapshot.empty(t0)
        before.games = [game]
        before.movie = film
        let after = WidgetSnapshot.empty(t0.addingTimeInterval(60))
        // Games loaded (the game was deleted), Movies still loading: the game goes, the film stays for now
        let out = WidgetCarryOver.snapshot(after, previous: before, loaded: [.games])
        #expect(out.value.games.isEmpty)
        #expect(out.value.movie == film)
        // every section loaded: nothing is kept
        let all = WidgetCarryOver.snapshot(after, previous: before, loaded: Set(WidgetCoverSection.allCases))
        #expect(all.value.games.isEmpty && all.value.movie == nil && all.kept.isEmpty)

        var side = WidgetSidecar(generatedAt: t0)
        side.backlog = [game, film]
        let empty = WidgetSidecar(generatedAt: t0.addingTimeInterval(60))
        #expect(WidgetCarryOver.sidecar(empty, previous: side, loaded: [.games]).value.backlog == [film])
        #expect(WidgetCarryOver.sidecar(empty, previous: side, loaded: [.games, .movies]).value.backlog.isEmpty)
        #expect(WidgetCoverSection.of(.episode) == .tv && WidgetCoverSection.of(.playlist) == .music)
    }

    // MARK: Names and memory

    @Test func aLetterSpacedNameIsOneWord() {
        #expect(WidgetLabels.isLetterSpaced("R O C K S T A R"))
        #expect(WidgetLabels.isLetterSpaced("A N E M O I A"))
        #expect(WidgetLabels.longestWord("R O C K S T A R") == "R O C K S T A R")
        for name in ["Old Summer Hits 😎", "vice city", "Listening List", "I Am A Cat", "rhythm from the heavens", "ANEMOIA"] {
            #expect(!WidgetLabels.isLetterSpaced(name), "\(name)")
        }
        #expect(WidgetLabels.longestWord("rhythm from the heavens") == "heavens")
    }

    @Test func aPosterCostsItsOwnProportionsAndTheCheckLeavesRoom() {
        // a 360 × 540 cover at 540 px: 360 × 540 × 4, not 540²
        #expect(WidgetImageSizing.cost(maxPixel: 540, width: 360, height: 540) == 360 * 540 * 4)
        #expect(WidgetImageSizing.cost(maxPixel: 270, width: 360, height: 540) == 180 * 270 * 4)
        #expect(WidgetImageSizing.canDecode(free: 0, cost: 10_000_000))
        #expect(WidgetImageSizing.canDecode(free: WidgetImageSizing.minFreeBytes + 1000, cost: 1000))
        #expect(!WidgetImageSizing.canDecode(free: WidgetImageSizing.minFreeBytes, cost: 1000))
    }

    /// What the publisher does to a widget file it finds, by its protection class: everything ends "until the first
    /// unlock" (readable while locked once unlocked, never unprotected).
    @Test func everyFileClassEndsUntilTheFirstUnlock() {
        let cases: [(String?, Bool)] = [
            (nil, true),
            (FileProtectionType.none.rawValue, true),
            (FileProtectionType.complete.rawValue, true),
            (FileProtectionType.completeUnlessOpen.rawValue, true),
            (FileProtectionType.completeUntilFirstUserAuthentication.rawValue, false),
        ]
        for (protection, upgrade) in cases {
            #expect(WidgetFileProtection.needsUpgrade(protection) == upgrade, "\(protection ?? "nil")")
        }
    }

    @Test func picturesAndDataGetAnExplicitProtection() {
        #expect(WidgetFileProtection.locksWithThePhone(FileProtectionType.complete.rawValue))
        #expect(WidgetFileProtection.locksWithThePhone(FileProtectionType.completeUnlessOpen.rawValue))
        #expect(!WidgetFileProtection.locksWithThePhone(FileProtectionType.completeUntilFirstUserAuthentication.rawValue))
        #expect(!WidgetFileProtection.locksWithThePhone(nil))
        #expect(WidgetFileProtection.data.contains(.atomic))
        #expect(WidgetFileProtection.pictures.contains(.atomic))
        // pictures can be the user's own photos (book covers, game pictures): never written unprotected
        #expect(WidgetFileProtection.pictures == WidgetFileProtection.data)
        #if os(iOS)
        #expect(!WidgetFileProtection.pictures.contains(.noFileProtection))
        #endif
    }
}
