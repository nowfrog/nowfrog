import AppIntents
import Foundation
import UniformTypeIdentifiers
import NowfrogCore

/// A destination of "Send to nowfrog" as Shortcuts shows it. The Journal is never one.
enum SendToNowfrogDestination: String, AppEnum {
    case smileAI, exploreIT, voiceMemos, books, rss, movies, tvShows, socialQueue, shop, finance, reminders, saved
    case games, notes, wardrobe

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "nowfrog Destination" }
    static var caseDisplayRepresentations: [SendToNowfrogDestination: DisplayRepresentation] {
        [.smileAI: "SmileAI", .exploreIT: "ExploreIT", .voiceMemos: "Voice Memos", .books: "Books", .rss: "RSS",
         .movies: "Movies", .tvShows: "TV Shows", .socialQueue: "Social Queue", .shop: "Shop", .finance: "Finance",
         .reminders: "Reminders", .saved: DisplayRepresentation(title: "Saved", synonyms: ["Read Later", "Pocket"]),
         .games: DisplayRepresentation(title: "Games", synonyms: ["HalfFrog"]), .notes: "Notes", .wardrobe: "Wardrobe"]
    }

    var destination: ShareDestination {
        switch self {
        case .smileAI: return .smileAI
        case .exploreIT: return .exploreIT
        case .voiceMemos: return .voiceMemos
        case .books: return .books
        case .rss: return .rss
        case .movies: return .movies
        case .tvShows: return .tvShows
        case .socialQueue: return .socialQueue
        case .shop: return .shop
        case .finance: return .finance
        case .reminders: return .reminders
        case .saved: return .saved
        case .games: return .games
        case .notes: return .notes
        case .wardrobe: return .wardrobe
        }
    }
}

/// "Send to nowfrog" for Shortcuts: the bulk upload. Takes any number of files (photos, videos, audio, PDF/EPUB,
/// bank statements, links, text) and sends each where the share sheet would (the same router), or everything to one
/// destination when it accepts it. The items wait in the inbox; a running nowfrog takes them at once, otherwise the
/// next time it opens. No Siri phrase: SmileAI and ExploreIT are Diary sections.
struct SendToNowfrogIntent: AppIntent {
    static var title: LocalizedStringResource { "Send to nowfrog" }
    static var description: IntentDescription {
        IntentDescription("Adds photos, videos, recordings, books, statements, links or text to the right nowfrog section. They wait on this iPhone if you are offline.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Items", supportedContentTypes: [.item])
    var files: [IntentFile]

    @Parameter(title: "Destination", description: "Leave empty to let nowfrog pick for each item.")
    var destination: SendToNowfrogDestination?

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$files) to nowfrog") {
            \.$destination
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let forced = destination?.destination
        let inbox = ShareIntake.writableInbox()
        var queued = ShareSummary()
        var skipped = 0
        for file in files {
            if try Self.stage(file, forced: forced, into: inbox, summary: &queued) == false { skipped += 1 }
        }
        let skippedNote = skipped > 0 ? " \(skipped) item\(skipped == 1 ? "" : "s") skipped (not something nowfrog takes)." : ""
        guard queued.total > 0 else { return .result(value: 0, dialog: "Nothing sent.\(skippedNote)") }
        if let intake = ShareIntake.live, intake.env != nil {
            let done = await intake.process()
            let line = done.text ?? "Sent to nowfrog."
            return .result(value: queued.total, dialog: "\(line)\(skippedNote)")
        }
        let line = queued.text?.replacingOccurrences(of: " added:", with: " sent:") ?? "Sent."
        return .result(value: queued.total, dialog: "\(line). nowfrog adds them the next time it opens.\(skippedNote)")
    }

    /// Writes one file into the inbox; false when nowfrog takes nothing of its kind.
    @MainActor
    static func stage(_ file: IntentFile, forced: ShareDestination?, into inbox: ShareInbox, summary: inout ShareSummary) throws -> Bool {
        let types = file.type.map { [$0.identifier] + Self.roots($0) } ?? []
        let name = file.filename
        let kind = ShareItemKind.classify(typeIdentifiers: types, filename: name.isEmpty ? nil : name)
        if kind == .url || kind == .text {
            guard let text = Self.text(file) else { return false }
            let item = ShareItem.text(text).normalized
            guard let d = ShareRouter.destination(for: item, forced: forced) else { return false }
            if case .link(let url, _) = item {
                try inbox.addLink(url, title: nil, destination: d, origin: .shortcuts)
            } else {
                try inbox.addText(text, destination: d, origin: .shortcuts)
            }
            summary.added(d)
            return true
        }
        let fallbackName = "item.\(file.type?.preferredFilenameExtension ?? "dat")"
        let filename = name.isEmpty ? fallbackName : name
        guard let d = ShareRouter.destination(for: .file(kind: kind, filename: filename), forced: forced) else { return false }
        if let url = file.fileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try inbox.addFile(at: url, move: false, filename: filename, kind: kind, destination: d, origin: .shortcuts)
        } else {
            try inbox.addData(file.data, filename: filename, kind: kind, destination: d, origin: .shortcuts)
        }
        summary.added(d)
        return true
    }

    private static func text(_ file: IntentFile) -> String? {
        let data: Data
        if let url = file.fileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let d = try? Data(contentsOf: url) else { return nil }
            data = d
        } else {
            data = file.data
        }
        // a .webloc is a property list with the address under URL
        if let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let address = plist["URL"] as? String {
            return address
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func roots(_ t: UTType) -> [String] {
        var out: [String] = []
        if t.conforms(to: .image) { out.append("public.image") }
        if t.conforms(to: .movie) { out.append("public.movie") }
        if t.conforms(to: .audio) { out.append("public.audio") }
        if t.conforms(to: .pdf) { out.append("com.adobe.pdf") }
        if t.conforms(to: .epub) { out.append("org.idpf.epub-container") }
        if t.conforms(to: .commaSeparatedText) { out.append("public.comma-separated-values-text") }
        if t.conforms(to: .url) && !t.conforms(to: .fileURL) { out.append("public.url") }
        if t.conforms(to: .plainText) { out.append("public.plain-text") }
        return out
    }
}
