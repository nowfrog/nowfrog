import AppIntents
import Foundation
import NowfrogCore

/// "Save Link": keeps a page, video or post in Library › Saved for offline reading. The link waits in the share inbox;
/// a running nowfrog takes it (and starts the download) at once, otherwise the next time it opens.
struct SaveLinkIntent: AppIntent {
    static var title: LocalizedStringResource { "Save Link" }
    static var description: IntentDescription {
        IntentDescription("Saves a web page, YouTube video, Instagram, TikTok, X or Reddit post to nowfrog Saved. nowfrog downloads it on this iPhone for offline reading.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Link")
    var url: URL

    @Parameter(title: "Title", description: "Optional; nowfrog reads it from the page otherwise.")
    var title: String?

    @Parameter(title: "Tags", description: "Optional, separated by commas. Kept when nowfrog is open.")
    var tags: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$url) in nowfrog") {
            \.$title
            \.$tags
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else {
            return .result(dialog: "Only web links can be saved.")
        }
        let cleanTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let env = ShareIntake.live?.env {
            try await env.saved.add(url, title: cleanTitle?.isEmpty == false ? cleanTitle : nil,
                                    tags: SavedQuery.parseTags(tags ?? ""), origin: .shortcuts)
            return .result(dialog: "Saved. Downloading it now.")
        }
        try ShareIntake.writableInbox().addLink(url, title: cleanTitle, destination: .saved, origin: .shortcuts)
        return .result(dialog: "Saved. nowfrog downloads it the next time it opens.")
    }
}
