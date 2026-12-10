import AppIntents
import Foundation
import UniformTypeIdentifiers
import NowfrogCore

/// A BufferBuddy channel as Siri and Shortcuts see it.
struct SocialChannelEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Social Channel" }
    static var defaultQuery: SocialChannelQuery { SocialChannelQuery() }

    let id: String
    let title: String
    let network: String

    init(_ channel: SocialChannel) {
        id = channel.id
        title = channel.title
        network = channel.rules.displayName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(network)")
    }
}

struct SocialChannelQuery: EntityStringQuery {
    private func active() async -> [SocialChannel] {
        let store = SocialStores.shared.store
        await store.load()
        return await store.snapshot().state.activeChannels
    }

    func entities(for identifiers: [SocialChannelEntity.ID]) async throws -> [SocialChannelEntity] {
        await active().filter { identifiers.contains($0.id) }.map(SocialChannelEntity.init)
    }

    func entities(matching string: String) async throws -> [SocialChannelEntity] {
        await active().filter {
            $0.title.localizedCaseInsensitiveContains(string) || $0.rules.displayName.localizedCaseInsensitiveContains(string)
        }.map(SocialChannelEntity.init)
    }

    func suggestedEntities() async throws -> [SocialChannelEntity] {
        await active().map(SocialChannelEntity.init)
    }
}

struct SocialIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// Bulk upload from Shortcuts: run it in a Repeat with Each over photos or files, one post per run.
/// The post appears in the Queue at once; files upload when nowfrog syncs (now, unless "Upload Now" is off).
struct AddPostToQueueIntent: AppIntent {
    static var title: LocalizedStringResource { "Add Post to Queue" }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var description: IntentDescription {
        IntentDescription("Adds a post to BufferBuddy's queue: text, photos or a video, a channel and an optional time. Asks first unless “Ask First” is off.")
    }

    @Parameter(title: "Text")
    var text: String

    @Parameter(title: "Media")
    var media: [IntentFile]?

    @Parameter(title: "Channel", description: "Leave empty for the default channel.")
    var channel: SocialChannelEntity?

    @Parameter(title: "Time", description: "Leave empty to let Check & Fill pick Buffer's next free slot.")
    var scheduledAt: Date?

    @Parameter(title: "Hashtags", description: "Separated by spaces or commas.")
    var hashtags: String?

    @Parameter(title: "Upload Now", description: "Turn off for all but the last post of a long batch to finish faster.", default: true)
    var uploadNow: Bool

    @Parameter(title: "Ask First", description: "Asks before adding the post. Turn off only in a batch Shortcut you built yourself.",
               default: true)
    var askFirst: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let stores = SocialStores.shared
        await stores.store.load()
        let state = await stores.store.snapshot().state
        guard let target = state.channel(channel?.id ?? state.activeChannelId) ?? state.activeChannels.first else {
            throw SocialIntentError(message: "No channel yet. Open nowfrog › Social › Queue and log in to BufferBuddy first.")
        }
        guard !target.isRetired else { throw SocialIntentError(message: "\(target.title) is retired. Pick another channel.") }
        if askFirst {
            // Publishing: Siri, Shortcuts and Apple Intelligence always ask before something goes to Buffer.
            let when = scheduledAt.map { "on \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "at the next free slot"
            let files = media?.count ?? 0
            let what = files == 0 ? "" : " with \(files) file\(files == 1 ? "" : "s")"
            try await requestConfirmation(result: .result(dialog: "Queue this post\(what) for \(target.title) \(when)? “\(String(text.prefix(140)))”"),
                                          confirmationActionName: .add)
        }

        var staged: [SocialLocalMedia] = []
        for file in media ?? [] {
            staged.append(try await Self.stage(file, stores: stores))
        }
        let tags = SocialCaption.normalizeTags((hashtags ?? "").components(separatedBy: .whitespaces))
        let rules = target.rules
        var options = SocialPostOptions()
        if rules.supportsPostType {
            options.instagramType = staged.count == 1 && staged[0].type == .video ? .reel : .post
        }
        let built = SocialCaption.build(body: text, tags: tags, firstComment: false)
        let problems = SocialValidation.issues(text: built.text, media: staged.map(\.type), rules: rules,
                                               instagramType: rules.supportsPostType ? options.instagramType : nil)
        if let blocking = problems.first(where: { $0.severity == .blocking }) {
            throw SocialIntentError(message: blocking.message)
        }
        let input = SocialDraftInput(text: built.text, channelId: target.id, tags: tags, media: staged.map(SocialMediaItem.local),
                                     scheduledAt: scheduledAt, platformMetadata: options.metadata(service: target.service, firstCommentText: nil))
        try await stores.perform(.create(input), syncNow: false)
        if uploadNow { await stores.syncSoon() }
        let left = await stores.store.pendingCount
        let when = scheduledAt.map { "for \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "for the next free slot"
        let tail = left > 0 ? " \(left) change\(left == 1 ? "" : "s") still waiting to upload." : ""
        return .result(dialog: "Added to \(target.title) \(when).\(tail)")
    }

    /// Copies the Shortcut's file into staging (from disk when Shortcuts gives a file, else from its data).
    static func stage(_ file: IntentFile, stores: SocialStores) async throws -> SocialLocalMedia {
        if let url = file.fileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try await stores.stage(file: url)
        }
        var ext = (file.filename as NSString).pathExtension
        if ext.isEmpty { ext = file.type?.preferredFilenameExtension ?? "" }
        if SocialStore.mediaType(forExtension: ext) == nil, file.type?.conforms(to: .movie) != true {
            return try await stores.stage(imageData: file.data)
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("shortcut-\(UUID().uuidString).\(ext.isEmpty ? "mov" : ext)")
        try file.data.write(to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        return try await stores.stage(file: temp)
    }
}
