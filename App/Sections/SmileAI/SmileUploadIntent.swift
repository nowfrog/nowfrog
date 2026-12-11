import AppIntents
import Foundation
import UniformTypeIdentifiers
import NowfrogCore

enum SmileUploadDestination: String, AppEnum {
    case gallery, shorts

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "SmileAI Destination" }
    static var caseDisplayRepresentations: [SmileUploadDestination: DisplayRepresentation] {
        [.gallery: DisplayRepresentation(title: "AI Photos", synonyms: ["Gallery"]), .shorts: "Shorts"]
    }

    var folder: SmileFolder { self == .shorts ? .tiky : .ai }
}

/// "Upload to SmileAI" for Shortcuts (spec §6: bulk upload from a Shortcuts action). The files wait in the
/// inbox and join the upload queue when nowfrog is next active, then go up with the sync. Deliberately no Siri
/// phrase: Diary content stays out of Siri (design §5).
struct UploadToSmileAIIntent: AppIntent {
    static var title: LocalizedStringResource { "Upload to SmileAI" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription {
        IntentDescription("Queues photos and videos for SmileAI AI Photos, or videos for Shorts. They upload the next time nowfrog is open.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Files", supportedContentTypes: [.image, .movie])
    var files: [IntentFile]

    @Parameter(title: "Destination", default: .gallery)
    var destination: SmileUploadDestination

    static var parameterSummary: some ParameterSummary {
        Summary("Upload \(\.$files) to SmileAI \(\.$destination)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let folder = destination.folder
        var queued = 0
        var skipped = 0
        for file in files {
            let name = file.filename.isEmpty ? "upload_\(UUID().uuidString.prefix(8))" : file.filename
            guard let ready = SmileUploadPrep.listable(file.data, name: name),
                  SmileNames.accepts(ready.name, folder: folder) else {
                skipped += 1
                continue
            }
            try SmileInbox.drop(ready.data, filename: ready.name, folder: folder, inbox: SmileAIPaths.inbox)
            queued += 1
        }
        let skippedNote = skipped > 0 ? " \(skipped) skipped (\(folder == .tiky ? "Shorts take videos only" : "not a photo or video"))." : ""
        return .result(dialog: "\(queued) file\(queued == 1 ? "" : "s") queued for SmileAI \(SmileUploadTarget.title(folder)).\(skippedNote)")
    }
}
