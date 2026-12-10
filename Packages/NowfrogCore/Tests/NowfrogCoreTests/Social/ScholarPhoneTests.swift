import Foundation
import XCTest
@testable import NowfrogCore

/// Google Scholar read on the phone: Google answers the Worker (Cloudflare) 403, a phone gets the profile page; the
/// app posts the page to the Worker, which parses and stores it like its own run.
final class ScholarPhoneTests: XCTestCase {
    static let profileHTML = """
    <html><body><div id="gsc_prf_in">A. Rossi</div>
    <table id="gsc_a_t"><tbody><tr class="gsc_a_tr"><td class="gsc_a_t"><a href="/citations?view_op=view_citation&amp;hl=en&amp;user=12_cGREAAAAJ&amp;citation_for_view=12_cGREAAAAJ:x" class="gsc_a_at">Paper</a></td></tr></tbody></table>
    </body></html>
    """

    static func html(_ status: Int, _ text: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/html; charset=UTF-8"], body: Data(text.utf8))
    }

    // MARK: Handles

    func testKeepsOnlyTheBareIdOfAPastedScholarOrScopusLink() {
        XCTAssertEqual(PresencePlatform.scholar.normalizedHandle("citations?user=12_cGREAAAAJ&hl=it&oi=ao"), "12_cGREAAAAJ")
        XCTAssertEqual(PresencePlatform.scholar.normalizedHandle("https://scholar.google.com/citations?hl=en&user=AbC-1_xyzAAAJ"), "AbC-1_xyzAAAJ")
        XCTAssertEqual(PresencePlatform.scholar.normalizedHandle("  12_cGREAAAAJ \n"), "12_cGREAAAAJ")
        XCTAssertEqual(PresencePlatform.scopus.normalizedHandle("https://www.scopus.com/authid/detail.uri?authorId=61032360100"), "61032360100")
        XCTAssertEqual(PresencePlatform.instagram.normalizedHandle(" @me "), "@me")
        XCTAssertEqual(ScholarPhone.userId("citations?user=12_cGREAAAAJ&hl=it&oi=ao"), "12_cGREAAAAJ")
    }

    func testSettingsKeepTheBareIdAndAnOldFileIsReadAsTheBareId() async throws {
        let cleaned = PresenceSettings(handles: [.scholar: "citations?user=12_cGREAAAAJ&hl=it&oi=ao", .youtube: " @me "]).cleaned()
        XCTAssertEqual(cleaned.handles, [.scholar: "12_cGREAAAAJ", .youtube: "@me"])
        let dir = try makeTempDir(self)
        try Data(#"{"handles":{"scholar":"citations?user=12_cGREAAAAJ&hl=it&oi=ao","scopus":"61032360100"}}"#.utf8)
            .write(to: dir.appendingPathComponent("settings.json"))
        let handles = await PresenceStore(directory: dir).settings().handles
        XCTAssertEqual(handles, [.scholar: "12_cGREAAAAJ", .scopus: "61032360100"])
    }

    func testAReadingKnowsWhenItCameFromThePhone() throws {
        let phone = try JSONFileStore.makeDecoder().decode(PresenceReading.self,
            from: Data(#"{"platform":"scholar","status":"ok","metrics":{"citations":3},"source":"phone"}"#.utf8))
        XCTAssertTrue(phone.isFromPhone)
        let worker = try JSONFileStore.makeDecoder().decode(PresenceReading.self, from: Data(#"{"platform":"scholar","status":"ok","metrics":{}}"#.utf8))
        XCTAssertFalse(worker.isFromPhone)
    }

    // MARK: Fetching the page

    func testFetchesTheProfilePageLikeMobileSafariWithASizeCap() async throws {
        let t = MockTransport { _ in Self.html(200, Self.profileHTML) }
        let page = try await ScholarPhoneClient(transport: t).fetch(handle: "citations?user=12_cGREAAAAJ&hl=it&oi=ao")
        XCTAssertEqual(page.id, "12_cGREAAAAJ")
        XCTAssertEqual(page.html, Data(Self.profileHTML.utf8))
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.method, "GET")
        XCTAssertEqual(req.url.absoluteString, "https://scholar.google.com/citations?user=12_cGREAAAAJ&hl=en&cstart=0&pagesize=100")
        XCTAssertEqual(req.maxBytes, 1_500_000)
        let agent = try XCTUnwrap(req.headers["User-Agent"])
        XCTAssertTrue(agent.contains("iPhone") && agent.contains("Safari"), agent)
        XCTAssertNotNil(req.headers["Accept-Language"])
        XCTAssertNil(req.headers["Authorization"])
    }

    func testACaptchaPageOrA429IsACaptcha() async {
        for response in [Self.html(200, "<form id=\"gs_captcha_f\">Please show you're not a robot</form>"),
                         Self.html(429, "Our systems have detected unusual traffic from your computer network"),
                         Self.html(200, "<html>Our systems have detected unusual traffic</html>")] {
            do {
                _ = try await ScholarPhoneClient(transport: MockTransport { _ in response }).fetch(handle: "12_cGREAAAAJ")
                XCTFail("expected a captcha")
            } catch {
                XCTAssertEqual(error as? ScholarPhoneError, .captcha)
            }
        }
        XCTAssertEqual(ScholarPhoneError.captcha.errorDescription, "Google asked for a captcha; open Scholar once in Safari")
    }

    func testOtherFailuresSayWhy() async {
        let cases: [(HTTPResponse?, String)] = [
            (Self.html(500, "oops"), "HTTP 500"),
            (Self.html(200, "<html>Sign in</html>"), "not a Scholar profile page"),
            (nil, "Too large"),
        ]
        for (response, why) in cases {
            let t = MockTransport { _ in
                guard let response else { throw HTTPLimitError.tooLarge(limit: 1_500_000) }
                return response
            }
            do {
                _ = try await ScholarPhoneClient(transport: t).fetch(handle: "12_cGREAAAAJ")
                XCTFail("expected an error for \(why)")
            } catch let ScholarPhoneError.unexpected(text) {
                XCTAssertTrue(text.contains(why), text)
            } catch {
                XCTFail("unexpected \(error)")
            }
        }
    }

    // MARK: Posting to the Worker

    private func workerClient(_ transport: MockTransport) -> PresenceClient {
        PresenceClient(api: APIClient(baseURL: URL(string: "https://w.example")!, auth: .bearer("t"), transport: transport))
    }

    func testPostsTheRawPageThenStoresTheDayAndThePapers() async throws {
        let dir = try makeTempDir(self)
        let store = PresenceStore(directory: dir)
        let transport = MockTransport { req in
            if req.method == "POST" && req.url.path == "/presence/readings/scholar" {
                return MockTransport.json(200, #"{"date":"2026-12-10","takenAt":"2026-12-10T08:00:00.000Z","readings":[{"platform":"scholar","status":"ok","metrics":{"citations":3,"publications":1},"source":"phone"}]}"#)
            }
            if req.method == "GET" && req.url.path == "/presence/papers" {
                return MockTransport.json(200, #"{"updatedAt":"2026-12-10T08:00:00.000Z","lists":[{"platform":"scholar","handle":"12_cGREAAAAJ","takenAt":"2026-12-10T08:00:00.000Z","total":1,"complete":true,"papers":[{"title":"Paper"}]}]}"#)
            }
            return MockTransport.json(404, "{}")
        }
        let page = ScholarPhonePage(id: "12_cGREAAAAJ", html: Data(Self.profileHTML.utf8))
        let snap = try await store.postScholarPage(page, client: workerClient(transport))
        XCTAssertEqual(snap.reading(.scholar)?.isFromPhone, true)
        let post = try XCTUnwrap(transport.requests.first { $0.method == "POST" })
        XCTAssertEqual(post.url.query, "user=12_cGREAAAAJ")
        XCTAssertEqual(post.headers["Content-Type"], "text/html; charset=utf-8")
        XCTAssertEqual(post.headers["Authorization"], "Bearer t")
        XCTAssertEqual(post.body, page.html)
        let stored = await store.snapshots()
        XCTAssertEqual(stored.first?.reading(.scholar)?.metrics["citations"], 3)
        let titles = await store.papers().list(.scholar)?.papers.map(\.title)
        XCTAssertEqual(titles, ["Paper"])
    }

    func testTheWorkersCaptchaAnswerIsACaptcha() async throws {
        let dir = try makeTempDir(self)
        let transport = MockTransport { _ in
            MockTransport.json(422, #"{"error":"Google asked for a captcha; open Scholar once in Safari","code":"captcha"}"#)
        }
        do {
            _ = try await PresenceStore(directory: dir).postScholarPage(ScholarPhonePage(id: "X", html: Data()), client: workerClient(transport))
            XCTFail("expected a captcha")
        } catch {
            XCTAssertEqual(error as? ScholarPhoneError, .captcha)
        }
    }

    // MARK: What the card says

    private func snap(_ day: String, _ reading: PresenceReading) -> PresenceSnapshot {
        PresenceSnapshot(date: day, takenAt: PresenceDay.date(day)!, readings: [reading])
    }

    private func ok(source: String? = nil) -> PresenceReading {
        PresenceReading(platform: .scholar, status: .ok, metrics: ["citations": 3], source: source)
    }

    private func failed(_ why: String) -> PresenceReading {
        PresenceReading(platform: .scholar, status: .unavailable, metrics: [:], error: why)
    }

    private let blocked = "HTTP 403: Google Scholar blocks the server's address; the app updates Scholar from your iPhone"

    func testThePhonesValueIsShownCalmlyOnLaterDays() {
        let label: (String) -> String = { "day \($0)" }
        let phoneThenBlocked = [snap("2026-12-09", ok(source: "phone")), snap("2026-12-10", failed(blocked))]
        XCTAssertEqual(PresenceScholar.quietLine(phoneThenBlocked, captcha: false, dayLabel: label), "Updated from your iPhone · day 2026-12-09")
        XCTAssertEqual(PresenceScholar.quietLine([snap("2026-12-10", ok(source: "phone"))], captcha: false, dayLabel: label),
                       "Updated from your iPhone · day 2026-12-10")
        // An older Worker without the explanation answered a bare 403.
        XCTAssertEqual(PresenceScholar.quietLine([snap("2026-12-09", ok(source: "phone")), snap("2026-12-10", failed("HTTP 403"))], captcha: false,
                                                 dayLabel: label), "Updated from your iPhone · day 2026-12-09")
    }

    func testACaptchaKeepsTheValueAndSaysWhatToDo() {
        let s = [snap("2026-12-09", ok(source: "phone"))]
        XCTAssertEqual(PresenceScholar.quietLine(s, captcha: true, dayLabel: { $0 }), "Google asked for a captcha; open Scholar once in Safari")
        XCTAssertEqual(PresenceScholar.quietLine([], captcha: true, dayLabel: { $0 }), "Google asked for a captcha; open Scholar once in Safari")
    }

    func testTheServersBlockIsNotAnErrorEitherBeforeThePhoneReadsScholar() {
        let label: (String) -> String = { $0 }
        XCTAssertEqual(PresenceScholar.quietLine([snap("2026-12-10", failed(blocked))], captcha: false, dayLabel: label),
                       "Google Scholar blocks the server · your iPhone updates it")
        XCTAssertEqual(PresenceScholar.quietLine([snap("2026-12-08", ok()), snap("2026-12-10", failed("HTTP 403"))], captcha: false, dayLabel: label),
                       "Google Scholar blocks the server · your iPhone updates it · last value from 2026-12-08")
    }

    func testOtherProblemsAndPlainWorkerReadingsHaveNoQuietLine() {
        let label: (String) -> String = { $0 }
        XCTAssertNil(PresenceScholar.quietLine([snap("2026-12-10", ok())], captcha: false, dayLabel: label))
        XCTAssertNil(PresenceScholar.quietLine([snap("2026-12-09", ok(source: "phone")), snap("2026-12-10", failed("Citation table not found"))],
                                               captcha: false, dayLabel: label))
        XCTAssertNil(PresenceScholar.quietLine([], captcha: false, dayLabel: label))
        XCTAssertTrue(PresenceScholar.isServerBlock("HTTP 429"))
        XCTAssertFalse(PresenceScholar.isServerBlock("HTTP 500"))
    }
}
