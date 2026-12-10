import XCTest
@testable import NowfrogCore

struct FakeResolver: SavedHostResolving {
    let table: [String: [String]]
    func addresses(of host: String) async -> [String] { table[host.lowercased()] ?? ["93.184.216.34"] }
}

final class SavedNetworkGuardTests: XCTestCase {
    // MARK: Host names and literals

    func testIPLiteralsInEveryNotationAndLocalNamesAreRefused() {
        for host in ["127.0.0.1", "127.1", "2130706433", "0x7f000001", "0x7f.1", "0177.0.0.1", "017700000001", "192.168.1.1",
                     "10.0.0.1", "8.8.8.8", "[::1]", "::1", "[::ffff:127.0.0.1]", "[fd00::1]", "localhost", "LOCALHOST.",
                     "printer.local", "nas.lan", "router.home.arpa", "svc.internal", "app.localhost", "router", "nas."] {
            XCTAssertTrue(SavedNetworkGuard.isBlockedHostName(host), host)
        }
        for host in ["example.com", "www.youtube.com", "i.redd.it", "news.example.com", "1password.com", "123.example.org", "localhost.example.com"] {
            XCTAssertFalse(SavedNetworkGuard.isBlockedHostName(host), host)
        }
        XCTAssertEqual(SavedNetworkGuard.ipv4Literal("2130706433"), [127, 0, 0, 1])
        XCTAssertEqual(SavedNetworkGuard.ipv4Literal("0x7f.1"), [127, 0, 0, 1])
        XCTAssertEqual(SavedNetworkGuard.ipv4Literal("0177.0.0.01"), [127, 0, 0, 1])
        XCTAssertNil(SavedNetworkGuard.ipv4Literal("example.com"))
    }

    func testOnlyWebAddressesPass() {
        XCTAssertTrue(SavedNetworkGuard.isAllowedWithoutResolving(URL(string: "https://example.com/a")!))
        XCTAssertFalse(SavedNetworkGuard.isAllowedWithoutResolving(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(SavedNetworkGuard.isAllowedWithoutResolving(URL(string: "ftp://example.com/a")!))
        XCTAssertFalse(SavedNetworkGuard.isAllowedWithoutResolving(URL(string: "http://[::1]:8080/")!))
        XCTAssertFalse(SavedNetworkGuard.isAllowedWithoutResolving(URL(string: "http://192.168.1.1/admin")!))
    }

    // MARK: Resolved addresses

    func testPrivateRanges() {
        for a in ["10.1.2.3", "127.0.0.1", "169.254.169.254", "172.16.0.1", "172.31.255.255", "192.168.0.10", "100.64.0.1",
                  "100.127.255.254", "0.0.0.0", "224.0.0.1", "255.255.255.255", "::", "::1", "fe80::1%en0", "fd12:3456::1",
                  "fc00::1", "::ffff:192.168.0.1", "::ffff:10.0.0.1", "64:ff9b::a00:1", "2002:c0a8:0101::1", "ff02::1", "nonsense"] {
            XCTAssertTrue(SavedNetworkGuard.isPrivateAddress(a), a)
        }
        for a in ["93.184.216.34", "8.8.8.8", "172.32.0.1", "100.128.0.1", "2606:2800:220:1:248:1893:25c8:1946", "::ffff:93.184.216.34",
                  "2a00:1450:4002:80a::200e"] {
            XCTAssertFalse(SavedNetworkGuard.isPrivateAddress(a), a)
        }
        XCTAssertEqual(SavedNetworkGuard.ipv6Bytes("::ffff:1.2.3.4"), [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 1, 2, 3, 4])
        XCTAssertEqual(SavedNetworkGuard.ipv6Bytes("::1"), Array(repeating: 0, count: 15) + [1])
    }

    func testNamesThatResolveInsideTheNetworkAreRefused() async throws {
        let resolver = FakeResolver(table: ["rebind.example": ["10.0.0.5"], "v6.example": ["2606:2800::1", "fd00::5"],
                                            "public.example": ["93.184.216.34", "2606:2800::1"]])
        try await SavedNetworkGuard.check(URL(string: "https://public.example/a")!, resolver: resolver)
        for bad in ["https://rebind.example/a", "https://v6.example/a", "http://127.0.0.1/", "http://nas.local/"] {
            do {
                try await SavedNetworkGuard.check(URL(string: bad)!, resolver: resolver)
                XCTFail(bad)
            } catch is SavedNetworkGuard.Blocked {}
        }
    }

    // MARK: In the archiver

    private func archiver(_ handler: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse,
                          resolver: FakeResolver = FakeResolver(table: [:]),
                          downloader: FakeDownloader = FakeDownloader()) throws -> (SavedArchiver, MockTransport) {
        let transport = MockTransport(handler)
        let a = SavedArchiver(store: SavedStore(directory: try makeTempDir(self)), transport: transport, downloader: downloader,
                              youtube: nil, muxer: nil, renderer: nil, resolver: resolver)
        return (a, transport)
    }

    private static let page = """
    <html><head><title>Frogs</title></head><body><article><h1>Frogs</h1>
    <p>Frogs are back in the pond, and the town council plans to protect the area with a new fence, some signs and a path.</p>
    <p>Volunteers count them every spring, writing down how many there are, where they sit and what the weather is like.</p>
    <p>The pond was nearly dry ten years ago, but a wet decade, a lot of patience and a small pump changed that, and now the frogs sing every night, loudly, from March to June, which the neighbours, mostly, do not mind at all.</p>
    <img src="http://10.0.0.1/cam.jpg"><img src="https://cdn.example.com/frog.jpg"><img src="https://rebind.example/x.jpg">
    </article></body></html>
    """

    func testLinksFromClaudeWaitForApprovalAndNeverReachThePrivateNetwork() async throws {
        let (a, transport) = try archiver { _ in HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(Self.page.utf8)) }
        let item = try await a.add(url: URL(string: "https://example.com/frogs")!, title: nil, tags: [], origin: .claude)
        XCTAssertEqual(item.state, .awaitingApproval)
        let untouched = await a.archive(item.id)
        XCTAssertEqual(untouched?.state, .awaitingApproval)
        XCTAssertTrue(transport.requests.isEmpty, "nothing is fetched before Andrea taps Save")
        _ = try await a.approve(item.id)
        let done = await a.archive(item.id)
        XCTAssertEqual(done?.state, .ready)
        XCTAssertEqual(transport.requests.first?.url.absoluteString, "https://example.com/frogs")

        let lan = try await a.add(url: URL(string: "http://192.168.1.1/admin")!, title: nil, tags: [], origin: .claude)
        _ = try await a.approve(lan.id)
        let refused = await a.archive(lan.id)
        XCTAssertEqual(refused?.state, .failed)
        XCTAssertTrue(refused?.problem?.contains("private network") == true)
        XCTAssertFalse(transport.requests.contains { $0.url.host == "192.168.1.1" })
    }

    func testDerivedAddressesAreCheckedEvenForLinksAndreaSharedHimself() async throws {
        let resolver = FakeResolver(table: ["rebind.example": ["192.168.0.20"]])
        let (a, transport) = try archiver({ r in
            if r.url.host == "news.example.com" {
                return HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(Self.page.utf8))
            }
            return HTTPResponse(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data([1, 2, 3]))
        }, resolver: resolver)
        let item = try await a.add(url: URL(string: "https://news.example.com/frogs")!, title: nil, tags: [], origin: .shareSheet)
        XCTAssertEqual(item.state, .queued, "Andrea's own links need no approval")
        let done = await a.archive(item.id)
        XCTAssertEqual(done?.state, .ready)
        let hosts = transport.requests.compactMap(\.url.host)
        XCTAssertTrue(hosts.contains("cdn.example.com"))
        XCTAssertFalse(hosts.contains("10.0.0.1"))
        XCTAssertFalse(hosts.contains("rebind.example"))
    }

    func testRedirectsAreFollowedOnlyToPublicAddresses() async throws {
        let (a, transport) = try archiver { r in
            switch r.url.absoluteString {
            case "https://short.example/x": return HTTPResponse(status: 302, headers: ["Location": "https://example.org/real"])
            case "https://example.org/real": return HTTPResponse(status: 200, headers: ["Content-Type": "text/html"], body: Data(Self.page.utf8))
            case "https://evil.example/x": return HTTPResponse(status: 301, headers: ["Location": "http://127.0.0.1:8080/admin"])
            default: return HTTPResponse(status: 404)
            }
        }
        let good = try await a.add(url: URL(string: "https://short.example/x")!, title: nil, tags: [], origin: .shareSheet)
        let followed = await a.archive(good.id)
        XCTAssertEqual(followed?.state, .ready)
        XCTAssertTrue(transport.requests.contains { $0.url.absoluteString == "https://example.org/real" })

        let bad = try await a.add(url: URL(string: "https://evil.example/x")!, title: nil, tags: [], origin: .shareSheet)
        let blocked = await a.archive(bad.id)
        XCTAssertEqual(blocked?.state, .failed)
        XCTAssertFalse(transport.requests.contains { $0.url.host == "127.0.0.1" }, "the redirect to the private address is not fetched")
    }
}
