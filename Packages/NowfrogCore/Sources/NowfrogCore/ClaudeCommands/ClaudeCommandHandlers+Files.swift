import Foundation

// MARK: - Notes

private struct NoteArgs: Decodable {
    let noteId: String?
    let path: String?
    let title: String?
    let text: String?
    let folder: String?
    let pinned: Bool?
}

private struct FolderArgs: Decodable {
    let name: String
    let newName: String?
}

private struct NoteImageArgs: Decodable {
    let photo: StagedFileRef
}

/// The Notes editor's picture pipeline (the app: at most 2048 px a side, JPEG 0.85, as Choose Photo stores a photo).
/// nil when the data is not an image it can read.
public protocol NoteImagePreparing: Sendable {
    func prepare(_ data: Data) async -> Data?
}

extension ClaudeCommandHandlers {
    /// The note after `notes.update`: the title line replaced when a title is given, everything after it replaced by
    /// `text` (Markdown; a "# " line there becomes a heading) when text is given.
    static func updatedNote(_ old: NoteDocument, title: String?, text: String?) -> NoteDocument {
        let blocks = old.blocks
        let titleIndex = blocks.firstIndex { !$0.kind.isAttachment && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var head: [NoteBlock] = blocks
        var rest: [NoteBlock] = []
        if let i = titleIndex {
            head = Array(blocks[...i])
            rest = Array(blocks[(i + 1)...])
        }
        if let t = title?.commandText {
            let block = NoteBlock(kind: .title, runs: [NoteRun(String(t.prefix(200)))])
            if titleIndex != nil { head[head.count - 1] = block } else { head.append(block) }
        }
        if let text {
            rest = NoteMarkdown.parse(String(text.prefix(50_000))).blocks.map { b in
                var b = b
                if b.kind == .title { b.kind = .heading }
                return b
            }
        }
        return NoteDocument(blocks: head + rest)
    }

    static func notes(_ store: NotesStore, images: (any NoteImagePreparing)? = nil) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        /// A live, unlocked note: nothing from outside ever changes a locked note.
        @Sendable func target(_ a: NoteArgs) async throws -> Note {
            guard let n = await store.find(noteId: a.noteId, path: a.path) else { throw ClaudeCommandError.missing("note") }
            guard !n.locked else { throw ClaudeCommandError.failed("the note is locked") }
            return n
        }
        /// An existing folder (any case) without locked notes.
        @Sendable func unlockedFolder(_ name: String) async throws -> String {
            guard let f = existingFolder(name, in: await store.folders()) else { throw ClaudeCommandError.missing("folder") }
            if await store.snapshot().notes.contains(where: { $0.folder == f && $0.locked }) {
                throw ClaudeCommandError.failed("the folder holds a locked note")
            }
            return f
        }

        h["notes.update"] = { args, ctx in
            let a = try ctx.decode(NoteArgs.self, args)
            let n = try await target(a)
            guard a.title != nil || a.text != nil else { return "nothing to change" }
            let old = await store.document(n.id) ?? NoteDocument()
            try await store.save(n.id, document: updatedNote(old, title: a.title, text: a.text))
            return nil
        }
        h["notes.add_image"] = { args, ctx in
            let a = try ctx.decode(NoteArgs.self, args)
            let ref = try ctx.decode(NoteImageArgs.self, args).photo
            let n = try await target(a)
            guard let images else { throw ClaudeCommandError.failed("this nowfrog cannot prepare note pictures") }
            let jpeg = try await withStagedImage(ref, ctx) { data in
                guard let jpeg = await images.prepare(data) else { throw ClaudeCommandError.failed("the photo is not an image nowfrog can read") }
                return jpeg
            }
            // The store checks the lock again: the note could have been locked while the photo downloaded.
            try await store.appendImage(n.id, jpeg: jpeg)
            return nil
        }
        h["notes.move"] = { args, ctx in
            let a = try ctx.decode(NoteArgs.self, args)
            let n = try await target(a)
            var folder: String?
            if let raw = a.folder?.commandText {
                // A folder that does not exist yet is made, as for notes Claude creates.
                if let f = existingFolder(raw, in: await store.folders()) {
                    folder = f
                } else {
                    folder = try await store.createFolder(raw)
                }
            }
            try await store.move(n.id, toFolder: folder)
            return nil
        }
        h["notes.pin"] = { args, ctx in
            let a = try ctx.decode(NoteArgs.self, args)
            guard let pinned = a.pinned else { throw ClaudeCommandError.badArgument("missing \"pinned\"") }
            let n = try await target(a)
            try await store.setPinned(n.id, pinned)
            return nil
        }
        h["notes.delete"] = { args, ctx in
            let a = try ctx.decode(NoteArgs.self, args)
            let n = try await target(a)
            try await store.delete(n.id)
            return nil
        }
        h["notes.folder_create"] = { args, ctx in
            let a = try ctx.decode(FolderArgs.self, args)
            try await store.createFolder(a.name)
            return nil
        }
        h["notes.folder_rename"] = { args, ctx in
            let a = try ctx.decode(FolderArgs.self, args)
            guard let new = a.newName else { throw ClaudeCommandError.badArgument("missing \"newName\"") }
            try await store.renameFolder(try await unlockedFolder(a.name), to: new)
            return nil
        }
        h["notes.folder_delete"] = { args, ctx in
            let a = try ctx.decode(FolderArgs.self, args)
            // Its notes go to Recently Deleted, as in the app.
            try await store.deleteFolder(try await unlockedFolder(a.name))
            return nil
        }
        return h
    }
}

// MARK: - Voice Memos

private struct MemoArgs: Decodable {
    let memoId: UUID
    let title: String?
    let folder: String?
    let favorite: Bool?
}

extension ClaudeCommandHandlers {
    static func voiceMemos(_ store: VoiceMemoStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func live(_ id: UUID) async throws {
            guard let m = await store.memo(id), m.deletedAt == nil else { throw ClaudeCommandError.missing("voice memo") }
        }
        @Sendable func folder(_ name: String) async throws -> String {
            guard let f = existingFolder(name, in: await store.folders()) else { throw ClaudeCommandError.missing("folder") }
            return f
        }

        h["voiceMemos.rename"] = { args, ctx in
            let a = try ctx.decode(MemoArgs.self, args)
            guard let title = a.title else { throw ClaudeCommandError.badArgument("missing \"title\"") }
            try await live(a.memoId)
            try await store.rename(a.memoId, to: title)
            return nil
        }
        h["voiceMemos.move"] = { args, ctx in
            let a = try ctx.decode(MemoArgs.self, args)
            try await live(a.memoId)
            var target: String?
            if let raw = a.folder?.commandText {
                if let f = existingFolder(raw, in: await store.folders()) {
                    target = f
                } else {
                    target = try await store.createFolder(raw)
                }
            }
            try await store.move(a.memoId, toFolder: target)
            return nil
        }
        h["voiceMemos.favorite"] = { args, ctx in
            let a = try ctx.decode(MemoArgs.self, args)
            guard let fav = a.favorite else { throw ClaudeCommandError.badArgument("missing \"favorite\"") }
            try await live(a.memoId)
            try await store.setFavorite(a.memoId, fav)
            return nil
        }
        h["voiceMemos.delete"] = { args, ctx in
            let a = try ctx.decode(MemoArgs.self, args)
            try await live(a.memoId)
            try await store.delete(a.memoId)
            return nil
        }
        h["voiceMemos.folder_create"] = { args, ctx in
            let a = try ctx.decode(FolderArgs.self, args)
            try await store.createFolder(a.name)
            return nil
        }
        h["voiceMemos.folder_rename"] = { args, ctx in
            let a = try ctx.decode(FolderArgs.self, args)
            guard let new = a.newName else { throw ClaudeCommandError.badArgument("missing \"newName\"") }
            try await store.renameFolder(try await folder(a.name), to: new)
            return nil
        }
        h["voiceMemos.folder_delete"] = { args, ctx in
            let a = try ctx.decode(FolderArgs.self, args)
            // Its recordings go to Recently Deleted, as in the app.
            try await store.deleteFolder(try await folder(a.name))
            return nil
        }
        return h
    }
}
