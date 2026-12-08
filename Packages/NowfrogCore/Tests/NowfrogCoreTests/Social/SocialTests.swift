import XCTest
@testable import NowfrogCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15

private func draft(_ id: Int?, status: SocialDraftStatus = .pending, channel: String? = "tt", at: Date? = nil,
                   created: Date = t0, posted: Date? = nil, text: String = "hello", client: String? = nil) -> SocialDraft {
    SocialDraft(serverId: id, clientId: client, text: text, channelId: channel, scheduledAt: at, createdAt: created,
                postedAt: posted, status: status)
}

final class SocialWireTests: XCTestCase {
    func testLegacyRowWithEmbeddedJSONStrings() throws {
        // A real first-version row: media and metadata are JSON text; metadata even double-encoded in 35 rows.
        let json = #"""
        [{"id":14,"text":"Hi\n\n#giraffe","channel_id":"abc","tags":"funny,giraffe",
          "media":"[{\"url\":\"https://h/media/uploads/1.mp4\",\"type\":\"video\"}]","scheduled_at":"2026-04-26T09:00:00Z",
          "platform_metadata":"\"{}\"","created_at":"2026-04-25T13:02:30.864Z","posted_at":null,"buffer_post_id":null,"status":"queued"}]
        """#
        let rows = try SocialWire.decoder().decode([SocialWire.Draft].self, from: Data(json.utf8))
        let d = rows[0].model
        XCTAssertEqual(d.serverId, 14)
        XCTAssertEqual(d.tags, ["funny", "giraffe"])
        XCTAssertEqual(d.media, [SocialMedia(url: "https://h/media/uploads/1.mp4", type: .video)])
        XCTAssertEqual(d.platformMetadata, [:])
        XCTAssertEqual(d.scheduledAt, SocialDates.parse("2026-04-26T09:00:00.000Z"))
        XCTAssertNotNil(SocialDates.parse("2026-04-25T13:02:30.864Z"))
        XCTAssertEqual(d.status, .queued)
    }

    func testV2DraftAndState() throws {
        let json = #"""
        {"api":2,"organization_id":"o","active_channel_id":"tt","daily_cron_enabled":true,"cron_hour_utc":9,"last_fill_at":null,
         "plan":{"name":"free","max_channels":3,"max_queue_per_channel":10},"organizations":[{"id":"o","name":"Org"}],
         "channels":[{"id":"ig","service":"instagram","name":"me","display_name":"Me","avatar":null,"channel_type":"profile",
           "descriptor":"Instagram","label":null,"kind":"personal","scheduling_type":"notification","scheduling_type_override":null,
           "filler_enabled":true,"max_queue":10,"is_queue_paused":false,"is_disconnected":false,"retired_at":null,"missing_since":null,
           "last_synced_at":null,"last_fill":{"at":"2026-12-01T08:00:00.000Z","filled":2,"failed":0,"queue_size":7,"slots":3},
           "counts":{"pending":1,"failed":0,"queued":7,"sending":0,"published":2,"overdue":0,"archive":2,"total":10}}]}
        """#
        let s = try SocialWire.decoder().decode(SocialWire.State.self, from: Data(json.utf8)).model
        XCTAssertEqual(s.api, 2)
        XCTAssertEqual(s.cronHourUtc, 9)
        XCTAssertEqual(s.plan, .free)
        let ig = try XCTUnwrap(s.channel("ig"))
        XCTAssertEqual(ig.schedulingType, .notification)
        XCTAssertNil(ig.schedulingTypeOverride)
        XCTAssertEqual(ig.lastFill?.queueSize, 7)
        XCTAssertEqual(ig.counts.queued, 7)
        XCTAssertEqual(SocialQueries.queueNumbers(ig).free, 3)
        XCTAssertEqual(ig.title, "Me")
    }

    func testDefaultSchedulingType() {
        XCTAssertEqual(SocialChannel.defaultSchedulingType(service: "instagram", channelType: "profile"), .notification)
        XCTAssertEqual(SocialChannel.defaultSchedulingType(service: "instagram", channelType: "business"), .automatic)
        XCTAssertEqual(SocialChannel.defaultSchedulingType(service: "linkedin", channelType: "profile"), .automatic)
    }
}

final class SocialRulesTests: XCTestCase {
    func testPerNetworkLimits() {
        let tiktok = SocialServiceRules.for("tiktok")
        XCTAssertTrue(SocialValidation.issues(text: "x", media: [], rules: tiktok).contains { $0.message.contains("needs a photo or a video") })
        XCTAssertTrue(SocialValidation.isPostable(SocialValidation.issues(text: "x", media: [.video], rules: tiktok)))
        let li = SocialServiceRules.for("linkedin")
        XCTAssertTrue(SocialValidation.isPostable(SocialValidation.issues(text: "text only", media: [], rules: li)))
        XCTAssertFalse(SocialValidation.isPostable(SocialValidation.issues(text: String(repeating: "a", count: 3001), media: [], rules: li)))
        let ig = SocialServiceRules.for("instagram")
        XCTAssertFalse(SocialValidation.isPostable(SocialValidation.issues(text: "x", media: [.image], rules: ig, instagramType: .reel)))
        XCTAssertFalse(SocialValidation.isPostable(SocialValidation.issues(text: "x", media: [.image, .image], rules: ig, instagramType: .story)))
        XCTAssertFalse(SocialValidation.isPostable(SocialValidation.issues(text: "x", media: [.video, .video], rules: ig)))
        let past = SocialValidation.issues(text: "x", media: [.video], rules: tiktok, scheduledAt: t0.addingTimeInterval(-60), now: t0)
        XCTAssertEqual(past.map(\.severity), [.warning])
    }

    func testHashtagsAppendedOrFirstComment() {
        XCTAssertEqual(SocialCaption.normalizeTags(["#a", "b, c", "A", " "]), ["a", "b", "c"])
        let appended = SocialCaption.build(body: "Hello ", tags: ["a", "b"], firstComment: false)
        XCTAssertEqual(appended.text, "Hello\n\n#a #b")
        XCTAssertNil(appended.firstComment)
        // B-19: with first comment on, the hashtags are not also in the caption.
        let comment = SocialCaption.build(body: "Hello", tags: ["a"], firstComment: true)
        XCTAssertEqual(comment.text, "Hello")
        XCTAssertEqual(comment.firstComment, "#a")
        XCTAssertEqual(SocialCaption.split(text: "Hello\n\n#a #b", tags: ["a", "b"]).body, "Hello")
    }

    func testPostOptionsRoundTrip() {
        var o = SocialPostOptions()
        o.instagramType = .reel
        o.shareToFeed = false
        let meta = o.metadata(service: "instagram", firstCommentText: "#a")
        XCTAssertEqual(meta["instagram"]?["type"], .string("reel"))
        XCTAssertEqual(meta["instagram"]?["shouldShareToFeed"], .bool(false))
        XCTAssertEqual(meta["instagram"]?["firstComment"], .string("#a"))
        let back = SocialPostOptions(metadata: meta, service: "instagram")
        XCTAssertEqual(back.instagramType, .reel)
        XCTAssertFalse(back.shareToFeed)
        XCTAssertTrue(back.firstComment)
        XCTAssertEqual(SocialPostOptions().metadata(service: "tiktok", firstCommentText: "#a"), [:])
    }
}

final class SocialQueriesTests: XCTestCase {
    func testListsFollowTheFixedArchiveRule() {
        let past = t0.addingTimeInterval(-3600)
        let future = t0.addingTimeInterval(3600)
        XCTAssertEqual(SocialQueries.list(of: draft(1, status: .queued, at: past), now: t0), .archive)
        XCTAssertEqual(SocialQueries.list(of: draft(1, status: .published), now: t0), .archive)
        XCTAssertEqual(SocialQueries.list(of: draft(1, status: .pending, at: past), now: t0), .overdue)
        XCTAssertEqual(SocialQueries.list(of: draft(1, status: .failed, at: past), now: t0), .overdue)
        XCTAssertEqual(SocialQueries.list(of: draft(1, status: .queued, at: future), now: t0), .upcoming)
        XCTAssertEqual(SocialQueries.list(of: draft(1, status: .queued), now: t0), .upcoming)
    }

    func testFilterByChannelWithDefaultAndSearch() {
        let ds = [draft(1, channel: "tt", text: "Giraffe fun"), draft(2, channel: nil, text: "old"), draft(3, channel: "li", text: "work")]
        XCTAssertEqual(SocialQueries.filter(ds, list: .all, channel: "tt", defaultChannel: "tt", now: t0).map(\.serverId), [1, 2])
        XCTAssertEqual(SocialQueries.filter(ds, list: .all, channel: nil, defaultChannel: "tt", query: "GIRAFFE", now: t0).map(\.serverId), [1])
    }

    func testSortOrders() {
        let a = draft(1, at: t0.addingTimeInterval(100), created: t0)
        let b = draft(2, at: nil, created: t0.addingTimeInterval(10))
        let c = draft(3, at: t0.addingTimeInterval(50), created: t0.addingTimeInterval(20))
        XCTAssertEqual(SocialQueries.sort([a, b, c], by: .scheduleAsc).map(\.serverId), [3, 1, 2])
        XCTAssertEqual(SocialQueries.sort([a, b, c], by: .scheduleDesc).map(\.serverId), [1, 3, 2])
        XCTAssertEqual(SocialQueries.sort([a, b, c], by: .newest).map(\.serverId), [3, 2, 1])
        XCTAssertEqual(SocialQueries.sort([a, b, c], by: .oldest).map(\.serverId), [1, 2, 3])
    }

    func testCounts() {
        let ds = [draft(1), draft(2, status: .failed, at: t0.addingTimeInterval(-1)), draft(3, status: .queued, channel: "li")]
        let c = SocialQueries.counts(ds, channel: "tt", defaultChannel: nil, now: t0)
        XCTAssertEqual(c.pending, 1)
        XCTAssertEqual(c.failed, 1)
        XCTAssertEqual(c.overdue, 1)
        XCTAssertEqual(c.total, 2)
    }

    func testBulkSchedule() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Rome")!
        // 2026-03-28 09:00 Rome, across the DST change: still 09:00 local each day.
        let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 9))!
        let days = SocialBulkSchedule.everyDays(start: start, days: 1).dates(count: 3, calendar: cal).compactMap { $0 }
        XCTAssertEqual(days.map { cal.component(.hour, from: $0) }, [9, 9, 9])
        XCTAssertEqual(SocialBulkSchedule.queue.dates(count: 2, calendar: cal), [nil, nil])
        let hours = SocialBulkSchedule.everyHours(start: start, hours: 6).dates(count: 2, calendar: cal)
        XCTAssertEqual(hours[1], start.addingTimeInterval(6 * 3600))
    }

    func testFillSummary() {
        let full = SocialFillRun(channels: [.init(channelId: "a", channelName: "A", filled: 0, failed: 0, queueSize: 10, slots: 0, reason: "queue_full")])
        XCTAssertEqual(full.summary, "Queue is already full!")
        let some = SocialFillRun(channels: [.init(channelId: "a", channelName: "A", filled: 3, failed: 1, queueSize: 7, slots: 0)])
        XCTAssertEqual(some.summary, "Queued 3 posts! · 1 failed")
        XCTAssertEqual(SocialFillRun(channels: [], notConfigured: true).summary, "Configure Buffer first!")
    }
}

final class SocialReplayTests: XCTestCase {
    let state = SocialState(api: 2, activeChannelId: "gg", channels: [
        SocialChannel(id: "gg", service: "tiktok", name: "giraffes"),
        SocialChannel(id: "li", service: "linkedin", name: "me", displayName: "Andrea"),
    ])

    func testCreateEditDeleteOffline() {
        let input = SocialDraftInput(clientId: "c1", text: "Hi", channelId: "li", tags: ["#x"],
                                     media: [.local(SocialLocalMedia(fileName: "f.mp4", type: .video, mimeType: "video/mp4"))])
        var s = SocialReplay.apply(.create(input), to: SocialSnapshot(state: state, drafts: []), now: t0)
        XCTAssertEqual(s.drafts.count, 1)
        XCTAssertEqual(s.drafts[0].ref, "c-c1")
        XCTAssertEqual(s.drafts[0].channelName, "Andrea")
        XCTAssertEqual(s.drafts[0].tags, ["x"])
        XCTAssertEqual(s.drafts[0].localMedia.count, 1)
        XCTAssertTrue(s.drafts[0].syncPending)
        // Applying the create again (it reached the server) does not duplicate.
        s = SocialReplay.apply(.create(input), to: s, now: t0)
        XCTAssertEqual(s.drafts.count, 1)
        s = SocialReplay.apply(.update(ref: "c-c1", patch: SocialDraftPatch(text: "Hey", setSchedule: true, scheduledAt: t0)), to: s, now: t0)
        XCTAssertEqual(s.drafts[0].text, "Hey")
        XCTAssertEqual(s.drafts[0].scheduledAt, t0)
        s = SocialReplay.apply(.delete(ref: "c-c1"), to: s, now: t0)
        XCTAssertTrue(s.drafts.isEmpty)
    }

    func testRetryClearsPastDate() {
        let base = SocialSnapshot(state: state, drafts: [draft(5, status: .failed, channel: "gg", at: t0.addingTimeInterval(-60))])
        let s = SocialReplay.apply(.retry(ref: "5", setSchedule: false, scheduledAt: nil), to: base, now: t0)
        XCTAssertEqual(s.drafts[0].status, .pending)
        XCTAssertNil(s.drafts[0].scheduledAt)
    }

    func testRetireMovesUnsentKeepsHistoryAndSwitchesDefault() {
        let base = SocialSnapshot(state: state, drafts: [
            draft(1, status: .queued, channel: "gg", at: t0.addingTimeInterval(-99)),
            draft(2, status: .pending, channel: "gg"),
            draft(3, status: .failed, channel: nil),
        ])
        let s = SocialReplay.apply(.retire(id: "gg", unsent: .move, to: "li"), to: base, now: t0)
        XCTAssertEqual(s.state.channel("gg")?.isRetired, true)
        XCTAssertEqual(s.state.channel("gg")?.fillerEnabled, false)
        XCTAssertEqual(s.drafts.map(\.channelId), ["gg", "li", "li"])
        XCTAssertEqual(s.drafts.map(\.status), [.queued, .pending, .pending])
        XCTAssertEqual(s.state.activeChannelId, "li")
        let deleted = SocialReplay.apply(.retire(id: "gg", unsent: .delete, to: nil), to: base, now: t0)
        XCTAssertEqual(deleted.drafts.map(\.serverId), [1])
    }

    func testClearArchiveOnlySentPosts() {
        let old = t0.addingTimeInterval(-7200)
        let base = SocialSnapshot(state: state, drafts: [
            draft(1, status: .queued, channel: "gg", at: old), draft(2, status: .pending, channel: "gg", at: old),
            draft(3, status: .published, channel: "li"),
        ])
        let s = SocialReplay.apply(.clearArchive(channelId: "gg"), to: base, now: t0)
        XCTAssertEqual(s.drafts.map(\.serverId), [2, 3])
    }

    func testChannelPatchAndOpCoding() throws {
        let op = SocialOp.channel(id: "li", patch: SocialChannelPatch(label: .some(nil), kind: "personal", maxQueue: 8))
        let data = try SocialStore.encode(op)
        let back = try SocialStore.decode(PendingChange(service: .bufferbuddy, kind: op.kind, payload: data, createdAt: t0))
        XCTAssertEqual(back, op)
        let s = SocialReplay.apply(op, to: SocialSnapshot(state: state, drafts: []), now: t0)
        XCTAssertEqual(s.state.channel("li")?.kind, "personal")
        XCTAssertEqual(s.state.channel("li")?.maxQueue, 8)
    }
}

final class SocialActivityTests: XCTestCase {
    func testQueuedAndPublishedOnceEach() {
        let ds = [
            draft(1, status: .queued, at: t0.addingTimeInterval(-60), posted: t0.addingTimeInterval(-3600)),
            draft(2, status: .queued, at: t0.addingTimeInterval(600), posted: t0.addingTimeInterval(-10)),
            draft(3, status: .pending),
            draft(nil, status: .queued, posted: t0, client: "x"),
        ]
        let plan = SocialActivityPlanner.plan(drafts: ds, recorded: [], now: t0)
        XCTAssertEqual(plan.events.map { "\($0.kind.rawValue):\($0.itemId)" }, ["queued:1", "published:1", "queued:2"])
        XCTAssertTrue(plan.events.allSatisfy { $0.section == .social })
        let again = SocialActivityPlanner.plan(drafts: ds, recorded: plan.keys, now: t0)
        XCTAssertTrue(again.events.isEmpty)
    }

    func testSearchItems() {
        let snap = SocialSnapshot(state: SocialState(api: 2, channels: [SocialChannel(id: "tt", service: "tiktok", name: "tt", label: "Main")]),
                                  drafts: [SocialDraft(serverId: 4, text: "Line one\nmore", channelId: "tt", tags: ["fun"], createdAt: t0)])
        let item = SocialSearch.items(snap, now: t0)[0]
        XCTAssertEqual(item.id, "social:4")
        XCTAssertEqual(item.title, "Line one")
        XCTAssertEqual(item.subtitle, "Main · Pending")
        XCTAssertTrue(item.body.contains("#fun"))
    }
}

final class SocialMultipartTests: XCTestCase {
    func testMultipartBodyAndUploadRequests() throws {
        let dir = try makeTempDir(self)
        let src = dir.appendingPathComponent("a.mp4")
        try Data([1, 2, 3]).write(to: src)
        let out = dir.appendingPathComponent("body")
        try SocialMultipart.write(file: src, fileName: "a.mp4", mimeType: "video/mp4", boundary: "B", to: out)
        let body = try Data(contentsOf: out)
        let expected = Data("--B\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.mp4\"\r\nContent-Type: video/mp4\r\n\r\n".utf8)
            + Data([1, 2, 3]) + Data("\r\n--B--\r\n".utf8)
        XCTAssertEqual(body, expected)

        let v2 = SocialUploadRequest.make(baseURL: URL(string: "https://bb.dev")!, token: "t", version: 2, mimeType: "video/mp4", fileSize: 3)
        XCTAssertEqual(v2.method, "PUT")
        XCTAssertEqual(v2.url.absoluteString, "https://bb.dev/api/v2/media")
        XCTAssertEqual(v2.headers["Content-Length"], "3")
        XCTAssertEqual(v2.headers["Authorization"], "Bearer t")
        let v1 = SocialUploadRequest.make(baseURL: URL(string: "https://bb.dev/")!, token: nil, version: 1, mimeType: "video/mp4", fileSize: 3, boundary: "B")
        XCTAssertEqual(v1.url.absoluteString, "https://bb.dev/api/upload")
        XCTAssertEqual(v1.headers["Content-Type"], "multipart/form-data; boundary=B")
        XCTAssertEqual(try SocialUploadRequest.decode(Data(#"{"url":"https://bb.dev/media/uploads/x.mp4","type":"video","key":"k"}"#.utf8)),
                       SocialMedia(url: "https://bb.dev/media/uploads/x.mp4", type: .video))
    }
}

final class SocialUploadResultTests: XCTestCase {
    func testUploadAnswers() throws {
        let ok = Data(#"{"url":"https://bb.dev/media/uploads/a.jpg","type":"image"}"#.utf8)
        XCTAssertEqual(try SocialUploadRequest.result(status: 201, contentType: "application/json", body: ok),
                       SocialMedia(url: "https://bb.dev/media/uploads/a.jpg", type: .image))
        XCTAssertThrowsError(try SocialUploadRequest.result(status: 200, contentType: "text/html", body: Data("<!DOCTYPE html>".utf8))) {
            XCTAssertEqual($0 as? APIError, .unauthorized)
        }
        XCTAssertThrowsError(try SocialUploadRequest.result(status: 413, contentType: "application/json", body: Data(#"{"error":"Too big"}"#.utf8))) {
            XCTAssertEqual($0 as? APIError, .rejected(status: 413, message: "Too big"))
        }
        XCTAssertThrowsError(try SocialUploadRequest.result(status: 502, contentType: nil, body: Data())) {
            XCTAssertEqual($0 as? APIError, .server(status: 502))
        }
        XCTAssertEqual(UserFolder.social.rawValue, "Social")
    }
}
