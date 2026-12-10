import AppIntents
import Foundation
import UniformTypeIdentifiers
import NowfrogCore

/// Shortcuts action "Add Photos to ExploreIT": many photos at once, with hashtags and a rating (5 = liked).
/// The photos go into the ExploreIT inbox (plain files, safe even if the app is not fully started), then the
/// running app takes them into its upload queue and starts uploading. Whatever is not up when the action ends
/// keeps uploading later, photo by photo. A shortcut with "Show in Share Sheet" makes it reachable from Photos.
/// Nothing about the photos is spoken or shown: ExploreIT is a Diary section.
struct AddPhotosToExploreITIntent: AppIntent {
    static var title: LocalizedStringResource { "Add Photos to ExploreIT" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription {
        IntentDescription("Uploads one or more photos to ExploreIT with the same hashtags. Photos wait on this iPhone if you are offline.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Photos", supportedContentTypes: [.image])
    var photos: [IntentFile]

    @Parameter(title: "Hashtags", description: "For example: #beach #summer")
    var hashtags: String?

    @Parameter(title: "Rating", description: "0 to 5; 5 shows the photo as liked on your Profile.", default: 0,
               inclusiveRange: (0, 5))
    var rating: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$photos) to ExploreIT") {
            \.$hashtags
            \.$rating
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let files = photos.map(\.data)
        guard !files.isEmpty else { return .result(value: 0, dialog: "No photos to add.") }
        let tags = ExploreTags.normalize(hashtags ?? "")
        let stars = max(0, min(5, rating))
        let inbox = ExploreInbox(directory: ExploreModel.inboxDirectory())
        let staged = try await Task.detached(priority: .userInitiated) {
            var count = 0
            for data in files {
                guard let prepared = ExploreImageWork.prepare(data) else { continue }
                try inbox.add(data: prepared.data, ext: prepared.ext, hashtags: tags, rating: stars)
                count += 1
            }
            return count
        }.value
        let skipped = files.count - staged
        let what = staged == 1 ? "1 photo" : "\(staged) photos"
        let note = skipped > 0 ? " \(skipped) file\(skipped == 1 ? " was" : "s were") not a readable image." : ""
        guard staged > 0 else { return .result(value: 0, dialog: "Nothing added.\(note)") }
        guard let waiting = await ExploreShortcutDelivery.deliver() else {
            return .result(value: staged, dialog: "\(what) saved for ExploreIT. They upload the next time nowfrog opens.\(note)")
        }
        if waiting == 0 {
            return .result(value: staged, dialog: "\(what) uploaded to ExploreIT.\(note)")
        }
        return .result(value: staged, dialog: "\(what) added to ExploreIT. \(waiting) still uploading; they finish on their own.\(note)")
    }
}

/// Hands the inbox to the running app and lets the upload run for a while (the action has a time budget).
@MainActor
enum ExploreShortcutDelivery {
    final class Flag { var done = false }

    /// Photos still waiting after up to 20 s of syncing, or nil when no ExploreIT model is running.
    static func deliver() async -> Int? {
        guard let model = ExploreModel.live else { return nil }
        await model.importInbox()
        let flag = Flag()
        Task { @MainActor in
            await model.syncNow()
            flag.done = true
        }
        for _ in 0..<40 {
            if flag.done { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return await model.store.snapshot().photos.filter(\.pendingUpload).count
    }
}
