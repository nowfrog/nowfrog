import UIKit
import NowfrogCore

/// What one or many photos can do in the rest of nowfrog. ExploreIT, SmileAI and Social need the originals
/// (Google Drive); a Note, a Journal entry, a FrogShop item and the share sheet fall back to the thumbnail when
/// Drive is not connected. Reminders hold no pictures, so they are not a target.
enum PhotoAction: String, CaseIterable, Identifiable {
    case exploreit, smileai, social, note, journal, shop, share

    var id: String { rawValue }

    var title: String {
        switch self {
        case .exploreit: return "Send to ExploreIT"
        case .smileai: return "Send to SmileAI"
        case .social: return "Social Draft"
        case .note: return "New Note"
        case .journal: return "New Journal Entry"
        case .shop: return "New FrogShop Item"
        case .share: return "Share…"
        }
    }

    var symbol: String {
        switch self {
        case .exploreit: return "photo.on.rectangle.angled"
        case .smileai: return "face.smiling"
        case .social: return "paperplane"
        case .note: return "note.text.badge.plus"
        case .journal: return "book.closed"
        case .shop: return "bag.badge.plus"
        case .share: return "square.and.arrow.up"
        }
    }

    var needsOriginals: Bool { self == .exploreit || self == .smileai || self == .social }
}

extension PhotosModel {
    /// Runs an action from the UI, with a short message at the bottom while it works and when it is done.
    func run(_ action: PhotoAction, ids: [String]) {
        toast = action == .share ? nil : "Preparing \(ids.count) item\(ids.count == 1 ? "" : "s")…"
        Task {
            do {
                let msg = try await perform(action, ids: ids)
                toast = msg.isEmpty ? nil : msg
            } catch {
                toast = error.localizedDescription
            }
        }
    }

    /// The bytes to send: the original from Drive, or (when allowed) the thumbnail.
    private func bytes(_ p: PhotoEntry, originalsOnly: Bool) async throws -> Data {
        if originals.connected || originalsOnly {
            do {
                // An edited photo goes out as it looks (like Photos): the original rendered with its edit.
                if !p.isVideo, let e = edits[p.id], e.render != nil || pendingTurn(p.id) != 0 {
                    return try await renderForUpload(e)
                }
                return try await originals.data(for: p)
            } catch {
                // Drive failed: the thumbnail still serves a note or a share.
                if originalsOnly { throw error }
            }
        }
        guard let d = await thumbs.data(for: p) else { throw GoogleDriveError.notFound(p.path) }
        return d
    }

    private func tempFile(_ data: Data, name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photos-send-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name)
        try data.write(to: u, options: .atomic)
        return u
    }

    /// Runs an action on photos (in the given order); returns a short summary. Throws with a readable reason.
    @discardableResult
    func perform(_ action: PhotoAction, ids: [String], text: String? = nil) async throws -> String {
        let list = ids.compactMap(photo)
        guard !list.isEmpty else { throw ClaudeCommandError.failed("No photos") }
        guard let env else { throw ClaudeCommandError.failed("nowfrog is not ready") }
        if action.needsOriginals && !originals.connected {
            throw GoogleDriveError.notConnected
        }
        switch action {
        case .exploreit:
            let stills = list.filter { !$0.isVideo }
            guard !stills.isEmpty else { throw ClaudeCommandError.failed("ExploreIT takes photos, not videos") }
            var blobs: [Data] = []
            for p in stills { blobs.append(try await bytes(p, originalsOnly: true)) }
            let n = await env.exploreit.add(blobs, hashtags: "", rating: 0)
            guard n > 0 else { throw ClaudeCommandError.failed("ExploreIT is still preparing another batch; try again in a moment") }
            return "Sent \(n) to ExploreIT" + (stills.count < list.count ? " (videos skipped)" : "")
        case .smileai:
            var files: [SmilePickedFile] = []
            for p in list {
                let u = p.isVideo ? try await originals.file(for: p) : try tempFile(try await bytes(p, originalsOnly: true), name: p.fileName)
                files.append(SmilePickedFile(url: u, name: p.fileName, temporary: !p.isVideo))
            }
            await env.smileai.upload(files, to: .ai)
            return "Sent \(files.count) to SmileAI"
        case .social:
            guard await env.isLoggedIn(.bufferbuddy) else { throw ClaudeCommandError.failed("Log in to Social (BufferBuddy) first") }
            let stores = SocialStores.shared
            await stores.store.load()
            let state = await stores.store.snapshot().state
            guard let channel = state.activeChannels.first(where: { $0.id == state.activeChannelId }) ?? state.activeChannels.first else {
                throw ClaudeCommandError.failed("No Social channel")
            }
            var media: [SocialMediaItem] = []
            for p in list {
                let u = p.isVideo ? try await originals.file(for: p) : try tempFile(try await bytes(p, originalsOnly: true), name: p.fileName)
                media.append(.local(try await stores.stage(file: u)))
            }
            let caption = text ?? list.first.flatMap { library.meta[$0.id]?.caption } ?? ""
            try await stores.perform(.create(SocialDraftInput(text: caption, channelId: channel.id, media: media)))
            return "Social draft created with \(media.count) item\(media.count == 1 ? "" : "s")"
        case .note:
            let id = UUID()
            var blocks = [NoteBlock(kind: .title, runs: [NoteRun(titleFor(list))])]
            for p in list where !p.isVideo {
                guard let name = await env.notes.addAttachment(id, data: try await bytes(p, originalsOnly: false), name: p.fileName) else { continue }
                blocks.append(NoteBlock(kind: .image, attachment: name))
            }
            _ = await env.notes.save(id, document: NoteDocument(blocks: blocks), folder: nil)
            return "Note created"
        case .journal:
            if !env.journal.isUnlocked { await env.journal.unlock() }
            guard env.journal.isUnlocked,
                  let entry = await env.journal.create(JournalDraft(date: Date(), title: titleFor(list))) else {
                throw ClaudeCommandError.failed("The Journal is locked")
            }
            for p in list where !p.isVideo {
                let ext = (p.fileName as NSString).pathExtension.lowercased()
                _ = await env.journal.addAttachment(try await bytes(p, originalsOnly: false), kind: .photo,
                                                    ext: ext.isEmpty ? "jpg" : ext, to: entry.id)
            }
            return "Journal entry created"
        case .shop:
            var photos: [Data] = []
            for p in list where !p.isVideo {
                if let small = await ShopImages.thumbnailJPEG(from: try await bytes(p, originalsOnly: false)) { photos.append(small) }
            }
            _ = try await env.shop.create(title: titleFor(list), containerId: nil, link: nil, photos: photos)
            return "FrogShop item created"
        case .share:
            var urls: [URL] = []
            for p in list {
                if p.isVideo, originals.connected {
                    urls.append(try await originals.file(for: p))
                } else {
                    urls.append(try tempFile(try await bytes(p, originalsOnly: false), name: p.isVideo ? p.id + ".jpg" : p.fileName))
                }
            }
            NoteExport.present(urls)
            return ""
        }
    }

    private func titleFor(_ list: [PhotoEntry]) -> String {
        if let t = list.lazy.compactMap({ self.library.meta[$0.id]?.title }).first { return t }
        if let p = list.first, let d = p.takenDate() { return "Photos " + d.formatted(date: .abbreviated, time: .omitted) }
        return "Photos"
    }
}

/// Claude's `photos.send` commands, run through the same actions as the Photos screen.
@MainActor
final class PhotoCommandSender: PhotoSending {
    weak var model: PhotosModel?

    nonisolated func send(_ request: PhotoSendRequest) async throws -> String? {
        try await sendOnMain(request)
    }

    private func sendOnMain(_ request: PhotoSendRequest) async throws -> String? {
        guard let model else { throw ClaudeCommandError.failed("Photos is not ready") }
        if model.photos.isEmpty { await model.refresh() }
        let action: PhotoAction
        switch request.target {
        case .exploreit: action = .exploreit
        case .smileai: action = .smileai
        case .social: action = .social
        }
        do {
            return try await model.perform(action, ids: request.photoIDs, text: request.text)
        } catch let e as GoogleDriveError {
            throw ClaudeCommandError.failed(e.errorDescription ?? "Google Drive failed")
        }
    }
}
