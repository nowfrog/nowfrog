import Foundation
import WebKit
import NowfrogCore

/// Reads the owner's LinkedIn followers and connections on this phone with the owner's LinkedIn sign-in (its own web
/// data store, `WebLoginSite.linkedin`). First LinkedIn's own web JSON (Voyager `networkinfo`) through a session that
/// keeps no cookies; if that fails, the profile page in an off-screen web view of the same data store, read from its
/// text. The cookies go only to linkedin.com: never logged, written to a file or sent to the nowfrog Worker.
@MainActor
enum LinkedInPhoneReader {
    /// Returns the profile's text and address once its scripts filled it.
    static let pageScript = """
    const main = document.querySelector('main');
    const text = ((main && main.innerText) || (document.body && document.body.innerText) || '').slice(0, 60000);
    return JSON.stringify({ url: location.href, text: text });
    """

    private struct Page: Decodable {
        let url: String
        let text: String
    }

    /// Throws `LinkedInPhoneError.signedOut` when LinkedIn refused the session (sign in again).
    static func read(handle: String, cookies: [String: String], transport: any HTTPTransport) async throws -> ScopusPhoneReading {
        let jsonError: Error
        do {
            return try await LinkedInPhoneClient(transport: transport).read(handle: handle, cookies: cookies)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            jsonError = error
        }
        let slug = LinkedInPhone.slug(handle)
        guard !slug.isEmpty else { throw jsonError }
        let page: Page
        do {
            let loader = SavedPageLoader(resolver: SavedSystemResolver(), host: "www.linkedin.com", dataStore: WebLogins.store(for: .linkedin),
                                         script: pageScript, settle: .seconds(5))
            let json = try await loader.load(LinkedInPhone.profileURL(slug: slug))
            page = try JSONDecoder().decode(Page.self, from: Data(json.utf8))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw jsonError
        }
        guard let reading = try LinkedInPhone.pageReading(slug: slug, url: page.url, text: page.text) else { throw jsonError }
        return reading
    }
}
