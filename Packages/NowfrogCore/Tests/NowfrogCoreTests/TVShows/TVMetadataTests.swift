import XCTest
@testable import NowfrogCore

/// Search and metadata from the four public sources the web app uses (no TMDB in the standard edition).
final class TVMetadataTests: XCTestCase {
    static let tvmazeShow = """
    {"id":4,"name":"Arrow","genres":["Drama","Action"],"status":"Ended","runtime":60,"averageRuntime":null,
     "premiered":"2012-10-10","ended":"2020-01-28","rating":{"average":7.4},
     "network":{"name":"The CW","country":{"code":"US"}},"webChannel":null,
     "image":{"medium":"https://static.tvmaze.com/m.jpg","original":"https://static.tvmaze.com/o.jpg"},
     "summary":"<p><b>Arrow</b> &amp; friends</p>","url":"https://www.tvmaze.com/shows/4/arrow"}
    """
    static let tvmazeCast = """
    [{"person":{"id":7,"name":"Stephen Amell","image":{"medium":"https://p/7.jpg"}},"character":{"name":"Oliver"}},
     {"person":{"id":8,"name":"No Photo","image":null},"character":{"name":"Someone"}}]
    """
    static let tvmazeEpisodes = """
    [{"season":1,"number":2,"name":"Honor Thy Father","airdate":"2012-10-17","airstamp":"2012-10-18T00:00:00+00:00","runtime":60,
      "summary":"<p>Two</p>","image":{"medium":"https://e/2.jpg"}},
     {"season":1,"number":1,"name":"Pilot","airdate":"2012-10-10","airstamp":"2012-10-11T00:00:00+00:00","runtime":60,"summary":null,"image":null},
     {"season":1,"number":null,"name":"Special","airdate":"2012-10-01","airstamp":null,"runtime":30},
     {"season":2,"number":1,"name":"City of Heroes","airdate":"2013-10-09","airstamp":"2013-10-10T00:00:00+00:00","runtime":60}]
    """

    func route(_ table: [String: (Int, String)]) -> MockTransport {
        MockTransport { req in
            let url = req.url.absoluteString
            let hit = table.filter { url.contains($0.key) }.max { $0.key.count < $1.key.count }
            guard let (status, body) = hit?.value else { return MockTransport.json(404, "{}") }
            return MockTransport.json(status, body)
        }
    }

    func client(_ t: MockTransport) -> TVMetadataClient { TVMetadataClient(transport: t, pageDelay: 0) }

    func testTVMazeShowSnapshotMatchesTheWebApp() async throws {
        let t = route(["api.tvmaze.com/shows/4/cast": (200, Self.tvmazeCast),
                       "api.tvmaze.com/shows/4/episodes": (200, Self.tvmazeEpisodes),
                       "api.tvmaze.com/shows/4": (200, Self.tvmazeShow)])
        let (snap, eps) = try await client(t).fetchShow(.number(4))
        XCTAssertEqual(snap.id, .number(4))
        XCTAssertEqual(snap.name, "Arrow")
        XCTAssertEqual(snap.network, "The CW")
        XCTAssertEqual(snap.country, "US")
        XCTAssertEqual(snap.rating, 7.4)
        XCTAssertEqual(snap.runtime, 60)
        XCTAssertNil(snap.averageRuntime)
        XCTAssertEqual(snap.ended, "2020-01-28")
        XCTAssertEqual(snap.image?.original, "https://static.tvmaze.com/o.jpg")
        XCTAssertEqual(snap.cast.map(\.name), ["Stephen Amell", "No Photo"])
        XCTAssertEqual(snap.cast.first?.character, "Oliver")
        XCTAssertEqual(snap.cast.first?.personID, .int(7))
        XCTAssertNil(snap.cast.last?.image)
        // Regular episodes only, like /shows/{id}/episodes without specials.
        XCTAssertEqual(snap.episodeCount, 3)
        XCTAssertEqual(snap.seasonCount, 2)
        XCTAssertNil(snap.source)
        XCTAssertEqual(eps?.map(\.key.key), ["1-1", "1-2", "2-1"])
        XCTAssertEqual(eps?[1].summary, "Two")
        XCTAssertEqual(eps?[1].image, "https://e/2.jpg")
        XCTAssertEqual(eps?[0].airstamp, "2012-10-11T00:00:00+00:00")
        XCTAssertTrue(t.requests.contains { $0.url.absoluteString.contains("episodes?specials=1") })
    }

    func testJikanShowAndPagedEpisodes() async throws {
        let full = """
        {"data":{"mal_id":5,"url":"https://myanimelist.net/anime/5","title":"Kaubooi","title_english":"Cowboy",
         "images":{"jpg":{"image_url":"https://cdn.myanimelist.net/s.jpg","large_image_url":"https://cdn.myanimelist.net/l.jpg"}},
         "episodes":26,"status":"Finished Airing","aired":{"from":"1998-04-03T00:00:00+00:00","to":"1999-04-24T00:00:00+00:00"},
         "duration":"24 min per ep","score":8.75,"synopsis":"Space.","studios":[{"name":"Sunrise"},{"name":"Bandai"}],
         "genres":[{"name":"Action"}],"themes":[{"name":"Space"}]}}
        """
        let chars = """
        {"data":[{"character":{"mal_id":1,"name":"Spike","images":{"jpg":{"image_url":"https://c/1.jpg"}}},"role":"Main"},
                 {"character":{"mal_id":2,"name":"Extra","images":{"jpg":{"image_url":null}}},"role":"Background"}]}
        """
        let page1 = #"{"data":[{"mal_id":1,"title":"Asteroid Blues","aired":"1998-10-24T00:00:00+00:00"},{"mal_id":2,"title":"Episode 2","aired":null}],"pagination":{"has_next_page":true}}"#
        let page2 = #"{"data":[{"mal_id":3,"title":"Honky","aired":"1998-11-07T00:00:00+00:00"}],"pagination":{"has_next_page":false}}"#
        let t = route(["api.jikan.moe/v4/anime/5/full": (200, full), "api.jikan.moe/v4/anime/5/characters": (200, chars),
                       "api.jikan.moe/v4/anime/5/episodes?page=1": (200, page1), "api.jikan.moe/v4/anime/5/episodes?page=2": (200, page2)])
        let c = client(t)
        let (snap, _) = try await c.fetchShow(.string("mal-5"))
        XCTAssertEqual(snap.id, .string("mal-5"))
        XCTAssertEqual(snap.name, "Cowboy")
        XCTAssertEqual(snap.genres, ["Action", "Space"])
        XCTAssertEqual(snap.premiered, "1998-04-03")
        XCTAssertEqual(snap.status, "Ended")
        XCTAssertEqual(snap.runtime, 24)
        XCTAssertEqual(snap.network, "Sunrise, Bandai")
        XCTAssertEqual(snap.country, "JP")
        XCTAssertEqual(snap.cast.map(\.name), ["Spike"])
        XCTAssertEqual(snap.cast.first?.character, "Main")
        XCTAssertEqual(snap.episodeCount, 26)
        XCTAssertEqual(snap.source, "jikan")
        let eps = try await c.fetchEpisodes(.string("mal-5"), snapshot: snap)
        XCTAssertEqual(eps.map(\.number), [1, 2, 3])
        XCTAssertEqual(eps[0].airdate, "1998-10-24")
        XCTAssertEqual(eps[1].name, "")
        XCTAssertNil(eps[1].airdate)
    }

    func testKitsuShowAndEpisodes() async throws {
        let show = """
        {"data":{"id":"9","attributes":{"titles":{"en":"Kitsu Show","en_jp":"Kitsu"},"canonicalTitle":"Kitsu",
          "posterImage":{"small":"https://k/s.jpg","large":"https://k/l.jpg"},"startDate":"2020-01-05","endDate":null,
          "status":"current","episodeLength":23,"averageRating":"82.5","synopsis":"Fox.","slug":"kitsu-show","episodeCount":null}},
         "included":[{"type":"characters","id":"3","attributes":{"canonicalName":"Fox","image":{"original":"https://k/c.jpg"}}},
                     {"type":"mediaCharacters","id":"4","attributes":{}}]}
        """
        let eps = #"{"data":[{"attributes":{"seasonNumber":1,"number":1,"canonicalTitle":"One","airdate":"2020-01-05"}},{"attributes":{"seasonNumber":null,"number":2,"canonicalTitle":null,"airdate":null}}],"links":{}}"#
        let t = route(["kitsu.app/api/edge/anime/9?include": (200, show), "kitsu.app/api/edge/anime/9/episodes": (200, eps)])
        let c = client(t)
        let (snap, _) = try await c.fetchShow(.string("kitsu-9"))
        XCTAssertEqual(snap.name, "Kitsu Show")
        XCTAssertEqual(snap.status, "Running")
        XCTAssertEqual(snap.rating, 8.25)
        XCTAssertEqual(snap.url, "https://kitsu.app/anime/kitsu-show")
        XCTAssertEqual(snap.cast.map(\.name), ["Fox"])
        XCTAssertEqual(snap.image?.medium, "https://k/s.jpg")
        let list = try await c.fetchEpisodes(.string("kitsu-9"), snapshot: snap)
        XCTAssertEqual(list.map(\.key.key), ["1-1", "1-2"])
        XCTAssertEqual(t.requests.last?.headers["Accept"], "application/vnd.api+json")
    }

    func testAniListUsesTheAiringScheduleForDates() async throws {
        let detail = """
        {"data":{"Media":{"id":21,"title":{"english":null,"romaji":"Wan Piisu"},"coverImage":{"medium":"https://a/m.jpg","large":"https://a/l.jpg"},
          "episodes":null,"status":"RELEASING","startDate":{"year":1999,"month":10,"day":null},"endDate":{"year":null},
          "averageScore":88,"studios":{"nodes":[{"name":"Toei"}]},"genres":["Adventure"],"description":"Pirates &amp; more<br>",
          "siteUrl":"https://anilist.co/anime/21","characters":{"edges":[{"role":"MAIN","node":{"id":40,"name":{"full":"Luffy"},"image":{"medium":"https://a/c.jpg"}}}]}}}}
        """
        let schedule = """
        {"data":{"Media":{"episodes":null,"nextAiringEpisode":{"episode":4,"airingAt":1765224000},
          "airingSchedule":{"pageInfo":{"hasNextPage":false},"nodes":[{"episode":2,"airingAt":1764014400},{"episode":3,"airingAt":1764619200},{"episode":4,"airingAt":1765224000},{"episode":5,"airingAt":1765828800}]}}}}
        """
        let t = MockTransport { req in
            let body = String(decoding: req.body ?? Data(), as: UTF8.self)
            return MockTransport.json(200, body.contains("airingSchedule") ? schedule : detail)
        }
        let c = client(t)
        let (snap, _) = try await c.fetchShow(.string("al-21"))
        XCTAssertEqual(snap.name, "Wan Piisu")
        XCTAssertEqual(snap.premiered, "1999-10-01")
        XCTAssertNil(snap.ended)
        XCTAssertEqual(snap.status, "Running")
        XCTAssertEqual(snap.rating, 8.8)
        XCTAssertEqual(snap.cast.first?.character, "MAIN")
        XCTAssertEqual(snap.source, "anilist")
        XCTAssertEqual(snap.episodeCount, 0)
        let eps = try await c.fetchEpisodes(.string("al-21"), snapshot: snap)
        // Up to the last scheduled episode; dated where AniList knows the air time.
        XCTAssertEqual(eps.map(\.number), [1, 2, 3, 4, 5])
        XCTAssertNil(eps[0].airstamp)
        XCTAssertEqual(eps[3].airstamp, "2025-12-08T20:00:00Z")
        XCTAssertEqual(t.requests.first?.method, "POST")
    }

    func testAniListWithoutScheduleFallsBackToTheEpisodeCount() async throws {
        let t = MockTransport { _ in
            MockTransport.json(200, #"{"data":{"Media":{"episodes":3,"nextAiringEpisode":null,"airingSchedule":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}"#)
        }
        let eps = try await client(t).fetchEpisodes(.string("al-1"), snapshot: nil)
        XCTAssertEqual(eps.map(\.number), [1, 2, 3])
    }

    func testSearchQueriesAllFourSourcesAndDeduplicatesByTitle() async throws {
        let tvmaze = #"[{"score":1,"show":{"id":1,"name":"Cowboy Bebop","premiered":"2021-11-19","image":{"medium":"https://t/1.jpg"}}},{"score":0.5,"show":{"id":2,"name":"Other","premiered":null,"image":null}}]"#
        let jikan = #"{"data":[{"mal_id":1,"title":"Cowboy Bebop","title_english":"Cowboy Bebop","images":{"jpg":{"image_url":"x"}},"aired":{"from":"1998-04-03"},"episodes":26},{"mal_id":5,"title":"Tengoku","title_english":null,"images":{"jpg":{"image_url":"j"}},"aired":{"from":null},"episodes":null}]}"#
        let kitsu = #"{"data":[{"id":"7","attributes":{"titles":{"en":"Cowboy Bebop: The Movie"},"canonicalTitle":"x","posterImage":{"small":"k"},"startDate":"2001-09-01","episodeCount":1}}]}"#
        let t = MockTransport { req in
            let u = req.url.absoluteString
            if u.contains("tvmaze") { return MockTransport.json(200, tvmaze) }
            if u.contains("jikan") { return MockTransport.json(200, jikan) }
            if u.contains("kitsu") { return MockTransport.json(200, kitsu) }
            return MockTransport.json(500, "{}")  // AniList down: ignored
        }
        let results = await client(t).search("cowboy bebop")
        XCTAssertEqual(results.map(\.name), ["Cowboy Bebop", "Other", "Cowboy Bebop: The Movie", "Tengoku"])
        XCTAssertEqual(results.map(\.id), [.number(1), .number(2), .string("kitsu-7"), .string("mal-5")])
        XCTAssertEqual(results[0].year, "2021")
        XCTAssertEqual(results[2].episodes, 1)
        XCTAssertEqual(results[0].metaLine, "2021")
        XCTAssertEqual(results[2].metaLine, "2001 · 1 eps")
        XCTAssertTrue(t.requests.contains { $0.url.absoluteString.contains("q=cowboy%20bebop") })
        let empty = await client(t).search("   ")
        XCTAssertEqual(empty, [])
    }
}
