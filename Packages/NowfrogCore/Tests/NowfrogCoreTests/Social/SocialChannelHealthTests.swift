import XCTest
@testable import NowfrogCore

/// Buffer channel problems stay on their channel: the fill alert is one short line, the channel card says what is wrong,
/// and the connection shows a warning instead of turning red.
final class SocialChannelHealthTests: XCTestCase {
    static let noAccess = "GraphQL error: Actor can not access the specified channels."

    /// The owner's run of 2026-12-09: two disconnected channels, one without drafts, LinkedIn refused by Buffer.
    let run = SocialFillRun(channels: [
        .init(channelId: "ig", channelName: "_nowfrog (instagram)", filled: 0, failed: 0, queueSize: nil, slots: nil, reason: "disconnected"),
        .init(channelId: "tt", channelName: "nowfrog_ (tiktok)", filled: 0, failed: 0, queueSize: nil, slots: nil, reason: "disconnected"),
        .init(channelId: "gg", channelName: "giraffesgonewild_ (tiktok)", filled: 0, failed: 0, queueSize: 0, slots: 10, reason: "no_drafts"),
        .init(channelId: "li", channelName: "my-profile (linkedin)", filled: 0, failed: 0, queueSize: nil, slots: nil,
              reason: "no_access", error: noAccess),
    ])

    func testTheFillAlertIsOneLineWithoutPerChannelErrors() {
        XCTAssertEqual(run.summary, "No drafts available!")
        XCTAssertEqual(run.notice, "No drafts available! · 3 channels need attention (see their cards)")
        XCTAssertFalse(run.notice.contains("GraphQL"))
        XCTAssertFalse(run.notice.contains("\n"))
    }

    func testAnOldServerErrorReasonIsAlsoKeptOnItsChannel() {
        let r = SocialFillRun(channels: [
            .init(channelId: "gg", channelName: "G", filled: 2, failed: 0, queueSize: 3, slots: 5),
            .init(channelId: "li", channelName: "L", filled: 0, failed: 0, queueSize: nil, slots: nil, reason: "error", error: Self.noAccess),
        ])
        XCTAssertEqual(r.summary, "Queued 2 posts!")
        XCTAssertEqual(r.notice, "Queued 2 posts! · 1 channel needs attention (see its card)")
        let only = SocialFillRun(channels: [
            .init(channelId: "li", channelName: "L", filled: 0, failed: 0, queueSize: nil, slots: nil, reason: "error", error: "Boom"),
        ])
        XCTAssertEqual(only.summary, "Nothing was sent.")
        XCTAssertEqual(only.notice, "Nothing was sent. · 1 channel needs attention (see its card)")
    }

    func testAQuietRunHasNoAttentionPart() {
        let r = SocialFillRun(channels: [.init(channelId: "a", channelName: "A", filled: 0, failed: 0, queueSize: 10, slots: 0, reason: "queue_full")])
        XCTAssertEqual(r.notice, "Queue is already full!")
    }

    func testEachChannelSaysWhatIsWrong() {
        let refused = SocialChannel(id: "li", service: "linkedin", name: "profile",
                                    lastFill: SocialFillSnapshot(at: nil, filled: 0, failed: 0, queueSize: nil, slots: nil,
                                                                 reason: "no_access", error: Self.noAccess))
        XCTAssertEqual(refused.problem,
                       "Buffer refuses access to this channel. It may be locked by your plan's channel limit or belong to another organisation: check it in Buffer › Channels, then Refresh from Buffer.")
        // The same error from a server that still files it under "error".
        let legacy = SocialChannel(id: "li", service: "linkedin", name: "profile",
                                   lastFill: SocialFillSnapshot(at: nil, filled: 0, failed: 0, queueSize: nil, slots: nil,
                                                                reason: "error", error: Self.noAccess))
        XCTAssertEqual(legacy.problem, refused.problem)
        var locked = SocialChannel(id: "x", service: "tiktok", name: "x")
        locked.isLocked = true
        XCTAssertEqual(locked.problem, "Locked by Buffer: your plan allows fewer channels. Unlock it or remove another channel in Buffer.")
        let off = SocialChannel(id: "ig", service: "instagram", name: "ig", isDisconnected: true)
        XCTAssertEqual(off.problem, "Buffer lost the connection: reconnect the channel in Buffer.")
        let failed = SocialChannel(id: "g", service: "tiktok", name: "g",
                                   lastFill: SocialFillSnapshot(at: nil, filled: 0, failed: 0, queueSize: nil, slots: nil,
                                                                reason: "error", error: "Buffer API error: 400"))
        XCTAssertEqual(failed.problem, "Last fill failed: Buffer API error: 400")
        let fine = SocialChannel(id: "g", service: "tiktok", name: "g",
                                 lastFill: SocialFillSnapshot(at: nil, filled: 0, failed: 0, queueSize: 0, slots: 10, reason: "no_drafts"))
        XCTAssertNil(fine.problem)
        let retired = SocialChannel(id: "r", service: "tiktok", name: "r", isDisconnected: true, retiredAt: Date())
        XCTAssertNil(retired.problem, "retired channels are history, nothing to fix")
    }

    func testTheConnectionWarningCountsOnlyChannelsInUse() {
        var s = SocialState(api: 2, channels: [
            SocialChannel(id: "ig", service: "instagram", name: "_nowfrog", isDisconnected: true),
            SocialChannel(id: "gg", service: "tiktok", name: "giraffes"),
            SocialChannel(id: "old", service: "tiktok", name: "old", isDisconnected: true, missingSince: Date()),
        ])
        XCTAssertEqual(s.channelWarning, "Buffer: _nowfrog needs attention")
        s.channels.append(SocialChannel(id: "li", service: "linkedin", name: "profile",
                                        lastFill: SocialFillSnapshot(at: nil, filled: 0, failed: 0, queueSize: nil, slots: nil,
                                                                     reason: "no_access", error: Self.noAccess)))
        XCTAssertEqual(s.channelWarning, "Buffer: 2 channels need attention")
        XCTAssertNil(SocialState(api: 2, channels: [SocialChannel(id: "gg", service: "tiktok", name: "g")]).channelWarning)
    }

    func testIsLockedComesFromTheServerAndOldCachesStillDecode() throws {
        let json = #"{"api":2,"daily_cron_enabled":false,"channels":[{"id":"li","service":"linkedin","name":"a","is_locked":true,"#
            + #""last_fill":{"at":"2026-12-09T18:42:36.197Z","filled":0,"failed":0,"queue_size":null,"slots":null,"reason":"no_access","error":"x"}}]}"#
        let s = try SocialWire.decoder().decode(SocialWire.State.self, from: Data(json.utf8)).model
        XCTAssertEqual(s.channels.first?.isLocked, true)
        XCTAssertEqual(s.channels.first?.lastFill?.reason, "no_access")
        // A channel cached on the phone before this field existed.
        let cached = try JSONEncoder().encode(SocialChannel(id: "a", service: "tiktok", name: "a"))
        var dict = try JSONSerialization.jsonObject(with: cached) as! [String: Any]
        dict.removeValue(forKey: "isLocked")
        let old = try JSONDecoder().decode(SocialChannel.self, from: JSONSerialization.data(withJSONObject: dict))
        XCTAssertNil(old.isLocked)
    }

    // "Send to Social queue" from RSS: a draft for the default channel with the item's text.
    func testAQueueItemBecomesADraftForTheDefaultChannel() {
        let item = SocialQueueItem(title: "Frogs win", url: URL(string: "https://f.example/1")!, note: "Look", source: .rss)
        let state = SocialState(api: 2, activeChannelId: "gg", channels: [
            SocialChannel(id: "ig", service: "instagram", name: "ig"),
            SocialChannel(id: "gg", service: "tiktok", name: "g"),
        ])
        let input = SocialQueueRouting.draft(for: item, state: state, clientId: "c1")
        XCTAssertEqual(input, SocialDraftInput(clientId: "c1", text: "Look\n\nFrogs win\nhttps://f.example/1", channelId: "gg"))
        // The default channel was retired: the first channel still in use.
        let retired = SocialState(api: 2, activeChannelId: "gg", channels: [
            SocialChannel(id: "gg", service: "tiktok", name: "g", retiredAt: Date()),
            SocialChannel(id: "li", service: "linkedin", name: "l"),
        ])
        XCTAssertEqual(SocialQueueRouting.draft(for: item, state: retired, clientId: "c1")?.channelId, "li")
        // No channel known yet (never synced): nothing to queue, the caller copies the text instead.
        XCTAssertNil(SocialQueueRouting.draft(for: item, state: .empty, clientId: "c1"))
    }
}
