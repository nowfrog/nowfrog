import Testing
@testable import NowfrogCore

@Suite struct PresenceCardOrderTests {
    @Test func savedOrderComesFirst() {
        let shown: [PresencePlatform] = [.youtube, .scopus, .linkedin, .instagram]
        let result = PresenceCardOrder.apply(shown, saved: ["instagram", "youtube"])
        #expect(result == [.instagram, .youtube, .scopus, .linkedin])
    }

    @Test func unknownAndHiddenNamesAreIgnored() {
        let shown: [PresencePlatform] = [.youtube, .tiktok]
        let result = PresenceCardOrder.apply(shown, saved: ["mastodon", "scholar", "tiktok"])
        #expect(result == [.tiktok, .youtube])
    }

    @Test func emptySavedOrderKeepsTheDefault() {
        let shown: [PresencePlatform] = [.youtube, .scopus]
        #expect(PresenceCardOrder.apply(shown, saved: []) == shown)
    }
}
