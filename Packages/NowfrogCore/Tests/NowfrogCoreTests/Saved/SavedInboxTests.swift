import XCTest
@testable import NowfrogCore

/// Links Claude saved through the connector wait in the nowfrog Worker until the app takes them.
final class SavedInboxTests: XCTestCase {
    func testTakesTheLinksAndAcknowledgesThem() async throws {
        let worker = MockTransport { r in
            switch (r.method, r.url.path) {
            case ("GET", "/saved/inbox"):
                return MockTransport.json(200, #"{"links":[{"url":"https://example.com/a","title":"A","tags":["read-later"],"addedAt":"2025-12-10T10:00:00Z"},{"url":"javascript:alert(1)"},{"url":"https://youtu.be/dQw4w9WgXcQ"}]}"#)
            case ("POST", "/saved/inbox/ack"):
                return MockTransport.json(200, #"{"links":[]}"#)
            default:
                return HTTPResponse(status: 404)
            }
        }
        let api = APIClient(baseURL: URL(string: "https://worker.test/")!, auth: .bearer("t"), transport: worker)
        var taken: [SavedInbox.Link] = []
        let n = try await SavedInbox.drain(api) { taken.append($0) }
        XCTAssertEqual(n, 2)
        XCTAssertEqual(taken.map(\.url.absoluteString), ["https://example.com/a", "https://youtu.be/dQw4w9WgXcQ"])
        XCTAssertEqual(taken.first?.title, "A")
        XCTAssertEqual(taken.first?.tags, ["read-later"])
        let ack = try XCTUnwrap(worker.requests.first { $0.url.path == "/saved/inbox/ack" })
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(ack.body)) as? [String: [String]]
        XCTAssertEqual(body?["urls"], ["https://example.com/a", "javascript:alert(1)", "https://youtu.be/dQw4w9WgXcQ"],
                       "every entry seen is acknowledged, the bad one too")
    }

    func testTakesTheFilesClaudeSentAndAcknowledgesThem() async throws {
        let worker = MockTransport { r in
            switch (r.method, r.url.path) {
            case ("GET", "/saved/inbox"):
                return MockTransport.json(200, #"{"links":[],"files":[{"id":"f1","filename":"Plan.pdf","bytes":4,"title":"The plan","tags":["work"],"addedAt":"x"},{"id":"../x","filename":"bad"},{"id":"f2","filename":"gone.txt","bytes":1}]}"#)
            case ("GET", "/saved/files/f1"):
                return HTTPResponse(status: 200, headers: ["Content-Type": "application/pdf"], body: Data("%PDF".utf8))
            case ("GET", "/saved/files/f2"):
                return HTTPResponse(status: 404, body: Data(#"{"error":"Not found"}"#.utf8))
            case ("POST", "/saved/inbox/ack"):
                return MockTransport.json(200, #"{"links":[],"files":[]}"#)
            default:
                return HTTPResponse(status: 404)
            }
        }
        let api = APIClient(baseURL: URL(string: "https://worker.test/")!, auth: .bearer("t"), transport: worker)
        var files: [(SavedInbox.File, Data)] = []
        let n = try await SavedInbox.drain(api, take: { _ in XCTFail("no links") }, takeFile: { files.append(($0, $1)) })
        XCTAssertEqual(n, 1)
        XCTAssertEqual(files.map(\.0), [SavedInbox.File(id: "f1", filename: "Plan.pdf", title: "The plan", tags: ["work"], note: nil)])
        XCTAssertEqual(files.first?.1, Data("%PDF".utf8))
        XCTAssertFalse(worker.requests.contains { $0.url.path.contains("..") }, "an id that is not a plain name is never asked for")
        let ack = try XCTUnwrap(worker.requests.first { $0.url.path == "/saved/inbox/ack" })
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(ack.body)) as? [String: [String]]
        XCTAssertEqual(body?["files"], ["f1", "../x", "f2"], "every file seen is acknowledged, the bad and the gone ones too")
        XCTAssertEqual(body?["urls"], [])
    }

    func testAFileIsNotAcknowledgedWhenKeepingItFails() async throws {
        let worker = MockTransport { r in
            switch (r.method, r.url.path) {
            case ("GET", "/saved/inbox"): return MockTransport.json(200, #"{"links":[],"files":[{"id":"f1","filename":"a.txt"}]}"#)
            case ("GET", "/saved/files/f1"): return HTTPResponse(status: 200, body: Data("a".utf8))
            default: return MockTransport.json(200, "{}")
            }
        }
        let api = APIClient(baseURL: URL(string: "https://worker.test/")!, auth: .bearer("t"), transport: worker)
        struct DiskFull: Error {}
        do {
            _ = try await SavedInbox.drain(api, take: { _ in }, takeFile: { _, _ in throw DiskFull() })
            XCTFail("expected the error")
        } catch is DiskFull {}
        XCTAssertFalse(worker.requests.contains { $0.method == "POST" })
    }

    func testAnOlderWorkerWithoutTheInboxIsSkipped() async throws {
        let worker = MockTransport { _ in HTTPResponse(status: 404, body: Data(#"{"error":"Not found"}"#.utf8)) }
        let api = APIClient(baseURL: URL(string: "https://worker.test/")!, auth: .bearer("t"), transport: worker)
        let n = try await SavedInbox.drain(api) { _ in XCTFail("nothing to take") }
        XCTAssertEqual(n, 0)
        XCTAssertEqual(worker.requests.count, 1, "no acknowledgement")
    }

    func testNothingIsAcknowledgedWhenSavingFails() async throws {
        let worker = MockTransport { r in
            r.method == "GET" ? MockTransport.json(200, #"{"links":[{"url":"https://example.com/a"}]}"#) : MockTransport.json(200, "{}")
        }
        let api = APIClient(baseURL: URL(string: "https://worker.test/")!, auth: .bearer("t"), transport: worker)
        struct DiskFull: Error {}
        do {
            _ = try await SavedInbox.drain(api) { _ in throw DiskFull() }
            XCTFail("expected the error")
        } catch is DiskFull {}
        XCTAssertFalse(worker.requests.contains { $0.method == "POST" })
    }
}
