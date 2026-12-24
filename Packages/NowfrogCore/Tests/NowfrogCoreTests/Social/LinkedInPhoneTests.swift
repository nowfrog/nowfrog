import Foundation
import Testing
@testable import NowfrogCore

/// LinkedIn read on the phone with the owner's own sign-in (the Worker gets HTTP 999): Voyager's networkinfo JSON,
/// else the profile page's text, then only the numbers go to the Worker.
@Suite struct LinkedInPhoneTests {
    static func json(_ status: Int, _ text: String, headers: [String: String] = ["Content-Type": "application/json"]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: Data(text.utf8))
    }

    static let cookies = ["li_at": "SECRET-SESSION", "JSESSIONID": "\"ajax:1234567890\"", "lang": "v=2&lang=en-us"]

    // MARK: Handles

    @Test func aPastedProfileLinkIsReducedToTheProfileName() {
        let link = "https://www.linkedin.com/in/andrea-morana-167615363?utm_source=share_via&utm_content=profile&utm_medium=member_ios"
        #expect(PresencePlatform.linkedin.normalizedHandle(link) == "andrea-morana-167615363")
        #expect(PresencePlatform.linkedin.normalizedHandle(" linkedin.com/in/some-one/ ") == "some-one")
        #expect(PresencePlatform.linkedin.normalizedHandle("some-one") == "some-one")
        #expect(PresencePlatform.tiktok.normalizedHandle("https://www.tiktok.com/@nowfrog_?lang=en") == "nowfrog_")
        #expect(PresencePlatform.tiktok.normalizedHandle("@nowfrog_") == "@nowfrog_")
        #expect(PresenceSettings(handles: [.linkedin: link]).cleaned().handles == [.linkedin: "andrea-morana-167615363"])
    }

    @Test func theSlugDropsAnAtAndATrailingSlash() {
        #expect(LinkedInPhone.slug("@some-one/") == "some-one")
        #expect(LinkedInPhone.slug("https://www.linkedin.com/in/some-one/") == "some-one")
    }

    @Test func networkInfoAndProfileAddresses() {
        #expect(LinkedInPhone.networkInfoURL(slug: "some-one").absoluteString
                == "https://www.linkedin.com/voyager/api/identity/profiles/some-one/networkinfo")
        #expect(LinkedInPhone.profileURL(slug: "some-one").absoluteString == "https://www.linkedin.com/in/some-one/")
        // An already encoded name is not encoded twice; a raw accent is encoded.
        #expect(LinkedInPhone.networkInfoURL(slug: "andr%C3%A9-x").absoluteString
                == "https://www.linkedin.com/voyager/api/identity/profiles/andr%C3%A9-x/networkinfo")
        #expect(LinkedInPhone.profileURL(slug: "andré-x").absoluteString == "https://www.linkedin.com/in/andr%C3%A9-x/")
    }

    // MARK: The request

    @Test func headersCarryTheCookiesAndTheCsrfTokenFromJSESSIONIDWithoutQuotes() throws {
        let h = try #require(LinkedInPhone.headers(cookies: Self.cookies))
        #expect(h["csrf-token"] == "ajax:1234567890")
        #expect(h["x-restli-protocol-version"] == "2.0.0")
        #expect(h["accept"] == "application/vnd.linkedin.normalized+json+2.1")
        let cookie = try #require(h["Cookie"])
        #expect(cookie == "JSESSIONID=\"ajax:1234567890\"; lang=v=2&lang=en-us; li_at=SECRET-SESSION")
        #expect(h["User-Agent"]?.contains("Safari") == true)
    }

    @Test func noHeadersWithoutTheCsrfCookie() {
        #expect(LinkedInPhone.headers(cookies: ["li_at": "x"]) == nil)
    }

    // MARK: Parsing Voyager

    @Test func readsTheNormalizedAnswer() throws {
        let body = """
        {"data":{"followersCount":1234,"connectionsCount":567,"followable":true,"$type":"com.linkedin.voyager.identity.profile.ProfileNetworkInfo",
        "*followingInfo":"urn:li:fs_followingInfo:x"},"included":[{"followerCount":1240,"$type":"com.linkedin.voyager.common.FollowingInfo"}]}
        """
        #expect(try LinkedInParse.networkInfo(Data(body.utf8)) == ["followers": 1234, "connections": 567])
    }

    @Test func readsTheCountsFromIncludedWhenDataOnlyPointsAtThem() throws {
        let body = """
        {"data":{"*elements":["urn:li:fs_profileNetworkInfo:x"]},"included":[
        {"$type":"com.linkedin.voyager.common.FollowingInfo","followerCount":88},
        {"$type":"com.linkedin.voyager.identity.profile.ProfileNetworkInfo","connectionsCount":42}]}
        """
        #expect(try LinkedInParse.networkInfo(Data(body.utf8)) == ["followers": 88, "connections": 42])
    }

    @Test func readsThePlainJSONAnswer() throws {
        let body = #"{"followingInfo":{"followerCount":15,"following":false},"connectionsCount":9,"followersCount":16}"#
        #expect(try LinkedInParse.networkInfo(Data(body.utf8)) == ["followers": 16, "connections": 9])
    }

    @Test func anAnswerWithoutCountsIsAnError() {
        #expect(throws: LinkedInPhoneError.self) { try LinkedInParse.networkInfo(Data(#"{"data":{}}"#.utf8)) }
        #expect(throws: LinkedInPhoneError.self) { try LinkedInParse.networkInfo(Data("<html>".utf8)) }
    }

    // MARK: Parsing the page text

    @Test func readsTheProfilePageText() {
        #expect(LinkedInParse.pageText("Andrea\nResearcher\nMessina · Contact info\n1,234 followers\n500+ connections\nOpen to")
                == ["followers": 1234, "connections": 500])
        #expect(LinkedInParse.pageText("12 followers · 1 connection") == ["followers": 12, "connections": 1])
        #expect(LinkedInParse.pageText("1.2K followers") == ["followers": 1200])
    }

    @Test func readsTheItalianProfilePageText() {
        #expect(LinkedInParse.pageText("1.234 follower\nOltre 500 collegamenti") == ["followers": 1234, "connections": 500])
        #expect(LinkedInParse.pageText("87 follower · 64 collegamenti") == ["followers": 87, "connections": 64])
    }

    @Test func pageTextWithoutCountsIsEmpty() {
        #expect(LinkedInParse.pageText("Sign in to see who you already know").isEmpty)
    }

    @Test func loginPagesAreRecognised() {
        #expect(LinkedInPhone.isLoginPage("https://www.linkedin.com/login?session_redirect=x"))
        #expect(LinkedInPhone.isLoginPage("https://www.linkedin.com/authwall?trk=x"))
        #expect(LinkedInPhone.isLoginPage("https://www.linkedin.com/checkpoint/lg/login-submit"))
        #expect(LinkedInPhone.isLoginPage("https://www.linkedin.com/uas/login"))
        #expect(!LinkedInPhone.isLoginPage("https://www.linkedin.com/in/some-one/"))
    }

    @Test func thePageFallbackGivesAReadingOrSaysSignedOut() throws {
        let r = try LinkedInPhone.pageReading(slug: "some-one", url: "https://www.linkedin.com/in/some-one/", text: "12 followers\n10 connections")
        #expect(r == ScopusPhoneReading(handle: "some-one", metrics: ["followers": 12, "connections": 10], papers: nil))
        #expect(try LinkedInPhone.pageReading(slug: "some-one", url: "https://www.linkedin.com/in/some-one/", text: "Nothing here") == nil)
        #expect(throws: LinkedInPhoneError.signedOut) {
            try LinkedInPhone.pageReading(slug: "some-one", url: "https://www.linkedin.com/authwall?trk=x", text: "12 followers")
        }
    }

    // MARK: Answers

    @Test func refusedOrRedirectedToLoginMeansSignedOut() {
        #expect(throws: LinkedInPhoneError.signedOut) { try LinkedInPhone.check(Self.json(401, "")) }
        #expect(throws: LinkedInPhoneError.signedOut) { try LinkedInPhone.check(Self.json(403, "")) }
        #expect(throws: LinkedInPhoneError.signedOut) {
            try LinkedInPhone.check(Self.json(302, "", headers: ["location": "https://www.linkedin.com/login?session_redirect=x"]))
        }
        #expect(throws: LinkedInPhoneError.signedOut) {
            try LinkedInPhone.check(Self.json(200, "<html><form action=\"/uas/login-submit\"></form></html>", headers: ["Content-Type": "text/html"]))
        }
    }

    @Test func otherFailuresSayWhy() {
        #expect(throws: LinkedInPhoneError.unexpected("LinkedIn refused the request (HTTP 999)")) { try LinkedInPhone.check(Self.json(999, "")) }
        #expect(throws: LinkedInPhoneError.unexpected("HTTP 500")) { try LinkedInPhone.check(Self.json(500, "")) }
        #expect(throws: LinkedInPhoneError.unexpected("HTTP 301")) {
            try LinkedInPhone.check(Self.json(301, "", headers: ["Location": "https://www.linkedin.com/in/other/"]))
        }
    }

    @Test func aGoodAnswerGivesTheNumbers() throws {
        #expect(try LinkedInPhone.check(Self.json(200, #"{"data":{"followersCount":3,"connectionsCount":4}}"#)) == ["followers": 3, "connections": 4])
    }

    // MARK: The client

    @Test func theClientCallsVoyagerAndReturnsAReadingWithTheSlug() async throws {
        let t = MockTransport { _ in Self.json(200, #"{"data":{"followersCount":3,"connectionsCount":4}}"#) }
        let reading = try await LinkedInPhoneClient(transport: t).read(handle: "https://www.linkedin.com/in/some-one?utm_source=x", cookies: Self.cookies)
        #expect(reading == ScopusPhoneReading(handle: "some-one", metrics: ["followers": 3, "connections": 4], papers: nil))
        let req = try #require(t.requests.first)
        #expect(req.method == "GET")
        #expect(req.url.absoluteString == "https://www.linkedin.com/voyager/api/identity/profiles/some-one/networkinfo")
        #expect(req.headers["csrf-token"] == "ajax:1234567890")
        #expect(req.maxBytes != nil)
    }

    @Test func theClientWithoutTheCsrfCookieDoesNotCall() async {
        let t = MockTransport { _ in Self.json(200, "{}") }
        await #expect(throws: LinkedInPhoneError.self) {
            _ = try await LinkedInPhoneClient(transport: t).read(handle: "some-one", cookies: ["li_at": "x"])
        }
        #expect(t.requests.isEmpty)
    }

    @Test func errorsNeverShowTheCookies() {
        let all = [LinkedInPhoneError.signedOut, .unexpected("HTTP 500")].compactMap(\.errorDescription).joined()
        #expect(!all.contains("SECRET"))
        #expect(LinkedInPhoneError.signedOut.errorDescription?.contains("Sign in again") == true)
    }

    // MARK: The card

    static func snap(_ day: String, _ r: PresenceReading) -> PresenceSnapshot {
        PresenceSnapshot(date: day, takenAt: PresenceDay.date(day)!, readings: [r])
    }
    static let blocked = PresenceReading(platform: .linkedin, status: .unavailable, metrics: [:],
                                         error: "LinkedIn blocks automatic reads of profiles (it needs a signed-in browser)")
    static let phone = PresenceReading(platform: .linkedin, status: .ok, metrics: ["followers": 10], source: "phone")

    @Test func notSignedInAsksToSignIn() {
        #expect(PresenceLinkedIn.quietLine([Self.snap("2026-12-24", Self.blocked)], phone: .signedOut, dayLabel: { $0 })
                == "Sign in to LinkedIn to update automatically")
        #expect(PresenceLinkedIn.quietLine([Self.snap("2026-12-23", Self.phone), Self.snap("2026-12-24", Self.blocked)], phone: .signedOut,
                                           dayLabel: { $0 }) == "Sign in to LinkedIn to update automatically · last value from 2026-12-23")
        #expect(PresenceLinkedIn.needsSignIn(.signedOut))
        #expect(PresenceLinkedIn.signInTitle(.signedOut) == "Sign In to LinkedIn")
    }

    @Test func anExpiredSessionAsksToSignInAgain() {
        #expect(PresenceLinkedIn.quietLine([], phone: .expired, dayLabel: { $0 }) == "LinkedIn signed you out · sign in again to update")
        #expect(PresenceLinkedIn.needsSignIn(.expired))
        #expect(PresenceLinkedIn.signInTitle(.expired) == "Sign In Again")
    }

    @Test func aPhoneReadingIsShownAsUpdatedFromTheIPhoneEvenAfterTheServersBlock() {
        let snaps = [Self.snap("2026-12-23", Self.phone), Self.snap("2026-12-24", Self.blocked)]
        #expect(PresenceLinkedIn.quietLine(snaps, phone: .idle, dayLabel: { $0 }) == "Updated from your iPhone · 2026-12-23")
        #expect(PresenceLinkedIn.quietLine([Self.snap("2026-12-24", Self.phone)], phone: .updated(Date()), dayLabel: { $0 })
                == "Updated from your iPhone · 2026-12-24")
        #expect(!PresenceLinkedIn.needsSignIn(.idle))
    }

    @Test func signedInWithOnlyTheServersBlockSaysTheIPhoneUpdatesIt() {
        #expect(PresenceLinkedIn.quietLine([Self.snap("2026-12-24", Self.blocked)], phone: .reading, dayLabel: { $0 })
                == "LinkedIn blocks the server · your iPhone updates it")
    }

    @Test func aFailedPhoneReadSaysWhyShortly() {
        #expect(PresenceLinkedIn.quietLine([Self.snap("2026-12-24", Self.blocked)], phone: .failed("HTTP 500"), dayLabel: { $0 })
                == "Couldn't update from your iPhone: HTTP 500")
    }

    @Test func nothingSpecialWhenTheServerReadItItself() {
        let worker = PresenceReading(platform: .linkedin, status: .ok, metrics: ["followers": 10])
        #expect(PresenceLinkedIn.quietLine([Self.snap("2026-12-24", worker)], phone: .idle, dayLabel: { $0 }) == nil)
        #expect(PresenceLinkedIn.quietLine([], phone: .idle, dayLabel: { $0 }) == nil)
    }
}
