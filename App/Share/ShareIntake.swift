import SwiftUI
import UIKit
import AVFoundation
import NowfrogCore

/// Takes what the share extension and the "Send to nowfrog" action left in the inbox into the sections, through
/// their own models (offline-first: uploads and server changes go through each section's queue). Runs when the
/// app starts and every time it comes to the foreground; shows "12 items added: 9 SmileAI, 2 Voice Memos, 1 Books".
@MainActor @Observable
final class ShareIntake {
    /// The running app's intake, for the Shortcuts action (nil while the app isn't running).
    static weak var live: ShareIntake?

    struct FinancePrompt: Identifiable, Equatable {
        let id: String
        let filename: String
        let inboxDirectory: URL
    }

    /// A file waiting for the item it goes into (none picked, Shortcuts, or the picked one is gone), or for a yes to
    /// replace what that item has (a game's save).
    struct TargetPrompt: Identifiable, Equatable {
        let id: String
        let filename: String
        let inboxDirectory: URL
        let destination: ShareDestination
        let kind: ShareItemKind
        let target: ShareTarget?
        /// Set: "Replace the save of <title>?"; nil: pick the item.
        let replacing: String?
    }

    /// The summary banner, cleared after a few seconds.
    var banner: String?
    /// A bank statement waiting for its account (several accounts, none named in the file name).
    var financePrompt: FinancePrompt?
    var targetPrompt: TargetPrompt?

    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var bannerTask: Task<Void, Never>?
    /// Statements the owner put off ("Later") until the next launch.
    @ObservationIgnored private var postponed: Set<String> = []

    enum Outcome {
        case added(ShareDestination)
        case copied
        /// Kept for the next try (offline, not logged in, server down).
        case later(String)
        case needsAccount
        /// No usable item picked: the app asks which one.
        case needsTarget
        /// The picked game has a save: the app asks before replacing it.
        case needsReplace(String)
        case failed(String)
    }

    init() {
        Self.live = self
    }

    /// The inboxes: the shared App Group one, and the app's own (the Shortcuts action uses it without the group).
    nonisolated static func inboxes() -> [ShareInbox] {
        var out: [ShareInbox] = []
        if let shared = ShareContainer.sharedInbox() { out.append(shared) }
        out.append(localInbox())
        return out
    }

    nonisolated static func localInbox() -> ShareInbox {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ShareInbox(directory: support.appendingPathComponent("nowfrog/share-inbox", isDirectory: true))
    }

    /// The inbox new items go to: the shared one when there is an App Group.
    nonisolated static func writableInbox() -> ShareInbox {
        ShareContainer.sharedInbox() ?? localInbox()
    }

    // MARK: Processing

    /// Takes everything waiting; returns what happened (also shown in the banner).
    @discardableResult
    func process() async -> ShareSummary {
        guard let env else { return ShareSummary() }
        if running {
            again = true
            return ShareSummary()
        }
        running = true
        defer { running = false }
        var total = ShareSummary()
        repeat {
            again = false
            total = total + (await processOnce(env))
        } while again
        show(total)
        return total
    }

    private func processOnce(_ env: AppEnvironment) async -> ShareSummary {
        var summary = ShareSummary()
        var touched: Set<ShareDestination> = []
        for inbox in Self.inboxes() {
            inbox.sweepUnfinished(olderThan: Date().addingTimeInterval(-24 * 3600))
            for entry in inbox.entries() {
                if postponed.contains(entry.id) { continue }
                let outcome = await take(entry, inbox: inbox, env: env)
                switch outcome {
                case .added(let d):
                    summary.added(d)
                    touched.insert(d)
                    inbox.remove(entry)
                case .copied:
                    summary.copied += 1
                    inbox.remove(entry)
                case .later(let note):
                    // counted once, not at every return to the app
                    if entry.meta.attempts == 0 { summary.waiting += 1 }
                    try? inbox.recordAttempt(entry, note: note)
                case .needsAccount:
                    if financePrompt == nil {
                        financePrompt = FinancePrompt(id: entry.id, filename: entry.meta.filename ?? "Statement",
                                                      inboxDirectory: inbox.directory)
                    }
                case .needsTarget, .needsReplace:
                    if targetPrompt == nil {
                        var replacing: String?
                        if case .needsReplace(let title) = outcome { replacing = title }
                        targetPrompt = TargetPrompt(id: entry.id, filename: entry.meta.filename ?? Self.name(entry),
                                                    inboxDirectory: inbox.directory, destination: entry.meta.destination,
                                                    kind: entry.meta.kind, target: entry.meta.target, replacing: replacing)
                    }
                case .failed(let why):
                    summary.failed.append("\(Self.name(entry)): \(why)")
                    inbox.remove(entry)
                }
            }
        }
        if touched.contains(.smileAI) { env.smileai.scheduleSync(now: true) }
        if touched.contains(.exploreIT) {
            await env.exploreit.importInbox()
            Task { await env.sync(.exploreit) }
        }
        if !touched.isEmpty { ShareCatalogWriter.write(env) }
        return summary
    }

    private func take(_ entry: ShareInbox.Entry, inbox: ShareInbox, env: AppEnvironment) async -> Outcome {
        do {
            // A photo or file for a library item (a game, a note, a book…): the item picked in the share sheet.
            if entry.file != nil, ShareTargets.spec(entry.meta.destination, kind: entry.meta.kind) != nil {
                return try await ShareTargetIntake.take(entry, inbox: inbox, env: env)
            }
            switch entry.meta.destination {
            case .smileAI: return try await toSmileAI(entry, env)
            case .exploreIT: return try await toExploreIT(entry)
            case .voiceMemos: return try await toVoiceMemos(entry, env)
            case .books: return try toBooks(entry, env)
            case .rss: return try await toRSS(entry, env)
            case .movies: return try await toMovies(entry, env)
            case .tvShows: return try await toTVShows(entry, env)
            case .socialQueue: return try await toSocialQueue(entry, env)
            case .shop: return try await toShop(entry, env)
            case .finance: return await toFinance(entry, env, account: nil)
            case .reminders: return try await toReminders(entry, env)
            case .saved: return try await toSaved(entry, env)
            case .games, .notes, .wardrobe: return .failed("not a file")
            }
        } catch {
            if Self.isTemporary(error) { return .later(AppEnvironment.describe(error)) }
            return .failed(AppEnvironment.describe(error))
        }
    }

    nonisolated static func isTemporary(_ error: Error) -> Bool {
        switch error {
        case APIError.offline, APIError.server, APIError.unauthorized: return true
        case MoviesError.notConfigured: return true
        case is URLError: return true
        default: return false
        }
    }

    // MARK: Destinations

    private func toSmileAI(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        guard let file = entry.file else { return .failed("not a file") }
        let picked = SmilePickedFile(url: file, name: file.lastPathComponent, temporary: false)
        // AI Photos or Shorts as chosen in the share sheet or Saved; photos (and entries without a choice) AI Photos.
        let isVideo = entry.meta.kind == .video || SmileUploadPrep.isVideo(file, name: file.lastPathComponent)
        let folder = SmileUploadTarget.resolve(entry.meta.smileFolder, isVideo: isVideo, remembered: nil)
        guard let ready = await SmileUploadPrep.prepare(picked, for: folder) else { return .failed("not a photo or video") }
        _ = try await env.smileai.store.stageUpload(file: ready.url, originalName: ready.name, folder: folder, move: ready.temporary)
        return .added(.smileAI)
    }

    private func toExploreIT(_ entry: ShareInbox.Entry) async throws -> Outcome {
        guard let file = entry.file else { return .failed("not a file") }
        let inbox = ExploreInbox(directory: ExploreModel.inboxDirectory())
        let ok = try await Task.detached(priority: .userInitiated) { () throws -> Bool in
            guard let data = try? Data(contentsOf: file), let prepared = ExploreImageWork.prepare(data) else { return false }
            try inbox.add(data: prepared.data, ext: prepared.ext, hashtags: "", rating: 0)
            return true
        }.value
        return ok ? .added(.exploreIT) : .failed("not a readable photo")
    }

    private func toVoiceMemos(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        guard let file = entry.file else { return .failed("not a file") }
        let audio = try await ShareAudio.prepare(file)
        let title = (file.lastPathComponent as NSString).deletingPathExtension
        let created = (try? FileManager.default.attributesOfItem(atPath: file.path)[.creationDate] as? Date) ?? Date()
        do {
            _ = try await env.voiceMemos.store.addRecording(from: audio.url, recordedAt: min(created, Date()), duration: audio.duration,
                                                            levels: [], folder: nil, title: title.isEmpty ? nil : title)
        } catch {
            try? FileManager.default.removeItem(at: audio.url)
            throw error
        }
        return .added(.voiceMemos)
    }

    /// The file goes to Documents/Books/Files (visible in Files, in the backup); the book is added to the library,
    /// named after the file, with a note pointing at it.
    private func toBooks(_ entry: ShareInbox.Entry, _ env: AppEnvironment) throws -> Outcome {
        guard let file = entry.file else { return .failed("not a file") }
        let folder = env.folders.url(.books).appendingPathComponent("Files", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = Self.unique(file.lastPathComponent, in: folder)
        try FileManager.default.copyItem(at: file, to: target)
        let parsed = ShareBookName.parse(file.lastPathComponent)
        var book = Book(id: UUID().uuidString.lowercased())
        book.status = .notStarted
        book.title = parsed.title
        if let author = parsed.author { book.authors = [author] }
        book.format = "eBook"
        book.notes = "File: Books/Files/\(target.lastPathComponent)"
        env.books.save(book, isNew: true, listIds: [], coverJPEG: nil)
        return .added(.books)
    }

    private func toRSS(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        if let file = entry.file {
            // An OPML list: every feed in it, as RSS › Import OPML does.
            let before = env.rss.errorMessage
            await env.rss.importOPML(from: file)
            if let error = env.rss.errorMessage, error != before { return .failed(error) }
            return .added(.rss)
        }
        guard let url = Self.link(entry) else { return .failed("not a link") }
        _ = try await env.rss.addFeed(url.absoluteString, folder: nil)
        return .added(.rss)
    }

    private func toMovies(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        guard let url = Self.link(entry) else { return .failed("not a link") }
        let id: Int
        switch ShareLink.classify(url) {
        case .tmdbMovie(let n):
            id = n
        case .imdb(let tt):
            id = try await env.movies.resolve(tt)
        case .letterboxd:
            let page = try await env.transport.send(HTTPRequest(method: "GET", url: url, headers: ["Accept": "text/html"], maxBytes: 4_000_000))
            guard let found = ShareLinkResolve.tmdbFromLetterboxd(html: String(decoding: page.body, as: UTF8.self)), !found.isTV else {
                return .failed("no film found on Letterboxd")
            }
            id = found.id
        default:
            return .failed("not a film link")
        }
        let movie = try await env.movies.preview(id)
        env.movies.add(movie, to: "watchlist", rating: nil, date: nil)
        return .added(.movies)
    }

    private func toTVShows(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        guard let url = Self.link(entry) else { return .failed("not a link") }
        let id: ShowID
        switch ShareLink.classify(url) {
        case .tvmaze(let n):
            id = .number(n)
        case .imdb(let tt):
            guard let lookup = ShareLinkResolve.tvmazeLookup(imdb: tt) else { return .failed("not a series link") }
            let r = try await env.transport.send(HTTPRequest(method: "GET", url: lookup, headers: ["Accept": "application/json"], maxBytes: 1_000_000))
            guard r.status == 200, let n = ShareLinkResolve.tvmazeId(json: r.body) else { return .failed("series not found on TVMaze") }
            id = .number(n)
        case .tmdbTV(_, let query):
            let results = await env.tvShows.metadata.search(query)
            guard let first = results.first(where: { $0.source == .tvmaze }) ?? results.first else {
                return query.isEmpty ? .failed("series not found") : .later("search unavailable")
            }
            id = first.id
        default:
            return .failed("not a series link")
        }
        let show = try await env.tvShows.fetchShow(id)
        env.tvShows.setInList(show, "Watchlist", true)
        return .added(.tvShows)
    }

    private func toSocialQueue(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        if let file = entry.file {
            // A photo or video: a draft with it in the active channel (Bulk Upload's path), caption written later.
            let stores = SocialStores.shared
            guard await env.isLoggedIn(.bufferbuddy) else { return .later("log in to Social first") }
            await stores.store.load()
            let state = await stores.store.snapshot().state
            guard let channel = state.activeChannels.first(where: { $0.id == state.activeChannelId }) ?? state.activeChannels.first else {
                return .later("no Social channel yet")
            }
            let staged = try await stores.stage(file: file)
            try await stores.perform(.create(SocialDraftInput(text: "", channelId: channel.id, media: [.local(staged)])), syncNow: false)
            Task { await stores.syncSoon() }
            return .added(.socialQueue)
        }
        if let url = Self.link(entry) {
            let title = entry.meta.title ?? ShareSheetTitle.fallback(url)
            switch try await env.socialQueue.enqueue(SocialQueueItem(title: title, url: url, source: .social)) {
            case .queued: return .added(.socialQueue)
            case .copied: return .copied
            }
        }
        guard let text = entry.meta.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return .failed("empty") }
        let stores = SocialStores.shared
        if await env.isLoggedIn(.bufferbuddy) {
            await stores.store.load()
            let state = await stores.store.snapshot().state
            if let channel = state.activeChannels.first(where: { $0.id == state.activeChannelId }) ?? state.activeChannels.first {
                try await stores.perform(.create(SocialDraftInput(text: text, channelId: channel.id)))
                return .added(.socialQueue)
            }
        }
        UIPasteboard.general.string = text
        return .copied
    }

    private func toShop(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        guard let url = Self.link(entry) else { return .failed("not a link") }
        let title = entry.meta.title ?? ShareSheetTitle.fallback(url)
        _ = try await env.shop.create(title: title, containerId: nil, link: url.absoluteString, photos: [])
        return .added(.shop)
    }

    private func toFinance(_ entry: ShareInbox.Entry, _ env: AppEnvironment, account: UUID?) async -> Outcome {
        guard let file = entry.file else { return .failed("not a file") }
        let accounts = env.finance.accounts.filter { !$0.archived }
        // none yet (or Finance still loading): keep the statement for the next time
        guard !accounts.isEmpty else { return .later("no Finance account yet") }
        let choice = account ?? ShareFinanceGuess.account(filename: file.lastPathComponent,
                                                         accounts: accounts.map { (id: $0.id, name: $0.name) })
        guard let choice else { return .needsAccount }
        let result = await env.finance.importFile(file, into: choice)
        // FinanceModel answers with a line: "3 added · 1 already there", or the problem
        if result.range(of: #"^\d+ added"#, options: .regularExpression) != nil { return .added(.finance) }
        return .failed(result)
    }

    private func toReminders(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        var raw = entry.meta.text ?? ""
        if let url = Self.link(entry) {
            raw = (entry.meta.title ?? ShareSheetTitle.fallback(url)) + "\n" + url.absoluteString
        }
        let parts = ShareText.reminder(raw)
        guard !parts.title.isEmpty else { return .failed("empty") }
        let store = env.reminders.store
        let list = try await store.defaultListID()
        var reminder = try await store.add(title: parts.title, to: list)
        if !parts.notes.isEmpty {
            reminder.notes = parts.notes
            try await store.update(reminder)
        }
        return .added(.reminders)
    }

    /// Links and files go to Library › Saved; the page, video or post downloads on the phone right after.
    private func toSaved(_ entry: ShareInbox.Entry, _ env: AppEnvironment) async throws -> Outcome {
        let origin: SavedOrigin = entry.meta.origin == .shortcuts ? .shortcuts : .shareSheet
        if let url = Self.link(entry) {
            try await env.saved.add(url, title: entry.meta.title, tags: [], origin: origin)
            return .added(.saved)
        }
        guard let file = entry.file else { return .failed("not a link or a file") }
        try await env.saved.importFile(file, title: entry.meta.filename.map { ($0 as NSString).deletingPathExtension }, origin: origin)
        return .added(.saved)
    }

    // MARK: Finance prompt

    func importStatement(_ prompt: FinancePrompt, into account: UUID) async {
        financePrompt = nil
        guard let env else { return }
        let inbox = ShareInbox(directory: prompt.inboxDirectory)
        guard let entry = inbox.entries().first(where: { $0.id == prompt.id }) else { return }
        var summary = ShareSummary()
        switch await toFinance(entry, env, account: account) {
        case .added(let d):
            summary.added(d)
            inbox.remove(entry)
        case .failed(let why):
            summary.failed.append(why)
            inbox.remove(entry)
        default:
            break
        }
        show(summary)
        await process()
    }

    func postponeStatement(_ prompt: FinancePrompt) {
        postponed.insert(prompt.id)
        financePrompt = nil
        Task { await process() }
    }

    func discardStatement(_ prompt: FinancePrompt) {
        let inbox = ShareInbox(directory: prompt.inboxDirectory)
        if let entry = inbox.entries().first(where: { $0.id == prompt.id }) { inbox.remove(entry) }
        financePrompt = nil
        Task { await process() }
    }

    // MARK: Target prompt

    /// The item picked in the app (nil: a new one where the destination allows none picked, e.g. a new note).
    func chooseTarget(_ prompt: TargetPrompt, _ target: ShareTarget?) {
        let inbox = ShareInbox(directory: prompt.inboxDirectory)
        if let entry = inbox.entries().first(where: { $0.id == prompt.id }) { try? inbox.setTarget(entry, target) }
        targetPrompt = nil
        Task { await process() }
    }

    /// "Replace": the game's save is replaced by the shared file.
    func confirmReplace(_ prompt: TargetPrompt) {
        guard var target = prompt.target else { return chooseTarget(prompt, nil) }
        target.replaceConfirmed = true
        chooseTarget(prompt, target)
    }

    func postponeTarget(_ prompt: TargetPrompt) {
        postponed.insert(prompt.id)
        targetPrompt = nil
        Task { await process() }
    }

    func discardTarget(_ prompt: TargetPrompt) {
        let inbox = ShareInbox(directory: prompt.inboxDirectory)
        if let entry = inbox.entries().first(where: { $0.id == prompt.id }) { inbox.remove(entry) }
        targetPrompt = nil
        Task { await process() }
    }

    // MARK: Helpers

    private func show(_ summary: ShareSummary) {
        guard var text = summary.text else { return }
        if let reason = summary.failed.first, summary.failed.count == 1 { text += " (\(reason))" }
        banner = text
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    private static func link(_ entry: ShareInbox.Entry) -> URL? {
        if case .link(let url, _) = entry.item.normalized { return url }
        return nil
    }

    private static func name(_ entry: ShareInbox.Entry) -> String {
        entry.meta.filename ?? entry.meta.title ?? entry.meta.url ?? String((entry.meta.text ?? "item").prefix(30))
    }

    private static func unique(_ name: String, in folder: URL) -> URL {
        let fm = FileManager.default
        var candidate = folder.appendingPathComponent(name)
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }
}

/// A title for a link shared without one: the site and the path.
enum ShareSheetTitle {
    static func fallback(_ url: URL) -> String {
        let host = (url.host ?? "").replacingOccurrences(of: "www.", with: "")
        let path = url.path == "/" ? "" : url.path
        let text = host + path
        return text.isEmpty ? url.absoluteString : String(text.prefix(100))
    }
}

/// Shared audio as a Voice Memos file: M4A copied as it is, anything else converted.
enum ShareAudio {
    struct NotAudio: LocalizedError {
        var errorDescription: String? { "not a playable audio file" }
    }

    nonisolated static func prepare(_ url: URL) async throws -> (url: URL, duration: TimeInterval) {
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        let duration = seconds.isFinite ? max(0, seconds) : 0
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("share-audio-\(UUID().uuidString).m4a")
        if url.pathExtension.lowercased() == "m4a" {
            try FileManager.default.copyItem(at: url, to: out)
            return (out, duration)
        }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw NotAudio() }
        do {
            try await export.export(to: out, as: .m4a)
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw NotAudio()
        }
        return (out, duration)
    }
}
