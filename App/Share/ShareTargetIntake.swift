import SwiftUI
import UIKit
import UniformTypeIdentifiers
import NowfrogCore

/// Shared photos and files that go into a library item picked in the share sheet (`ShareTargets`): a game's save,
/// screenshot or cover; a note's attachment; a Wardrobe item; a Shop item's photo; a book's cover; a film's or a
/// show's screenshot. Each goes through the same model call as the section's own picker.
@MainActor
enum ShareTargetIntake {
    typealias Outcome = ShareIntake.Outcome

    static func take(_ entry: ShareInbox.Entry, inbox: ShareInbox, env: AppEnvironment) async throws -> Outcome {
        guard let file = entry.file else { return .failed("not a file") }
        let d = entry.meta.destination
        let kind = entry.meta.kind
        let target = ShareTargets.validated(entry.meta.target, for: d, kind: kind)
        // the destinations that need an item (all but Notes and Wardrobe): none picked, the app asks
        switch (d, target) {
        case (.notes, _): return try await toNote(file, target, env: env)
        case (.wardrobe, _): return try await toWardrobe(file, target, env: env)
        case (_, nil): return .needsTarget
        case (.games, let t?): return try await toGame(file, entry, t, inbox: inbox, env: env)
        case (.shop, let t?): return try await toShop(file, t, env: env)
        case (.books, let t?): return try await toBook(file, t, env: env)
        case (.movies, let t?): return try await toMovie(file, t, env: env)
        case (.tvShows, let t?): return try await toShow(file, t, env: env)
        default: return .failed("not taken there")
        }
    }

    // MARK: Games

    private static func toGame(_ file: URL, _ entry: ShareInbox.Entry, _ target: ShareTarget, inbox: ShareInbox,
                               env: AppEnvironment) async throws -> Outcome {
        let games = env.games
        // the library is read from the phone's copy: wait for it rather than miss a game
        guard games.loaded else { return .later("Games still loading") }
        let gameId: String
        if let id = target.id {
            guard let g = games.game(id) else { return .needsTarget }
            if ShareTargets.needsReplaceConfirmation(target, entry: ShareCatalog.Entry(id: g.id, title: g.title, hasFile: !g.saveFile.isEmpty)) {
                return .needsReplace(g.title)
            }
            gameId = id
        } else {
            let g = try await games.createGame(titled: target.title)
            gameId = g.id
            // a retry (the upload queue failed below) must not make a second game
            if let fresh = inbox.entries().first(where: { $0.id == entry.id }) {
                try? inbox.setTarget(fresh, ShareTarget(id: g.id, title: g.title, role: target.role, replaceConfirmed: true))
            }
        }
        switch target.role {
        case .save:
            try await games.importSave(file, to: gameId)
        case .cover:
            try await games.importCover(try Data(contentsOf: file), to: gameId)
        default:
            try await games.importScreenshot(try Data(contentsOf: file), to: gameId)
        }
        return .added(.games)
    }

    // MARK: Notes

    private static func toNote(_ file: URL, _ target: ShareTarget?, env: AppEnvironment) async throws -> Outcome {
        var noteId: UUID?
        if let id = target?.id {
            guard let uuid = UUID(uuidString: id), let n = env.notes.note(uuid), n.deletedAt == nil else { return .needsTarget }
            noteId = uuid
        }
        _ = try await env.notes.store.attachShared(file, name: file.lastPathComponent, to: noteId,
                                                   newTitle: target?.isNew == true ? target?.title : nil)
        return .added(.notes)
    }

    // MARK: Wardrobe

    private static func toWardrobe(_ file: URL, _ target: ShareTarget?, env: AppEnvironment) async throws -> Outcome {
        let data = try Data(contentsOf: file)
        guard let prepared = await WardrobeImaging.prepare(data) else { return .failed("not a readable photo") }
        if let id = target?.id {
            guard let uuid = UUID(uuidString: id), env.wardrobe.snapshot.items.contains(where: { $0.id == uuid }) else { return .needsTarget }
            try await env.wardrobe.replacePhoto(uuid, with: prepared.photo)
            return .added(.wardrobe)
        }
        // A new item, as Add from Photos makes it.
        var draft = WardrobeItemDraft()
        draft.category = .other
        draft.name = WardrobeItem.placeholderName
        draft.colors = prepared.colors
        _ = try await env.wardrobe.store.createItem(draft, photo: prepared.photo)
        return .added(.wardrobe)
    }

    // MARK: Shop

    private static func toShop(_ file: URL, _ target: ShareTarget, env: AppEnvironment) async throws -> Outcome {
        let data = try Data(contentsOf: file)
        guard let jpeg = await ShopImages.thumbnailJPEG(from: data) else { return .failed("not a readable photo") }
        if let id = target.id {
            guard let n = Int(id), env.shop.catalog.snapshot.items[n] != nil else { return .needsTarget }
            try await env.shop.store.addPhoto(itemId: n, jpeg: jpeg)
            Task { await env.shop.sync() }
        } else {
            _ = try await env.shop.create(title: target.title, containerId: nil, link: nil, photos: [jpeg])
        }
        return .added(.shop)
    }

    // MARK: Books

    private static func toBook(_ file: URL, _ target: ShareTarget, env: AppEnvironment) async throws -> Outcome {
        guard let image = UIImage(contentsOfFile: file.path), let jpeg = BookImageTools.jpeg(image) else {
            return .failed("not a readable photo")
        }
        let books = env.books
        if let id = target.id {
            guard var book = books.library.books.first(where: { $0.id == id }) else { return .needsTarget }
            if book.coverUrl.isEmpty {
                books.setCover(book, jpeg: jpeg)
            } else {
                // as the editor does: a photo replaces the cover link
                book.coverUrl = ""
                let lists = Set(books.library.lists.filter { $0.bookIds.contains(id) }.map(\.id))
                books.save(book, isNew: false, listIds: lists, coverJPEG: jpeg)
            }
        } else {
            var book = Book(id: UUID().uuidString.lowercased())
            book.status = .notStarted
            book.title = target.title
            books.save(book, isNew: true, listIds: [], coverJPEG: jpeg)
        }
        return .added(.books)
    }

    // MARK: Films and shows

    private static func toMovie(_ file: URL, _ target: ShareTarget, env: AppEnvironment) async throws -> Outcome {
        guard let id = target.id.flatMap(Int.init),
              let movie = env.movies.catalog.movies.values.lazy.flatMap({ $0 }).first(where: { $0.id == id }) else { return .needsTarget }
        let data = try Data(contentsOf: file)
        let types = UTType(filenameExtension: file.pathExtension).map { [$0] } ?? []
        env.movies.addScreenshots(movie, [MoviesPhotoPrep.prepare(data, types: types, index: 1)])
        return .added(.movies)
    }

    private static func toShow(_ file: URL, _ target: ShareTarget, env: AppEnvironment) async throws -> Outcome {
        guard let key = target.id, env.tvShows.doc.shows[key] != nil else { return .needsTarget }
        let data = try Data(contentsOf: file)
        guard let jpeg = await Task.detached(priority: .userInitiated, operation: { TVScreenshotEncoder.jpeg(from: data) }).value else {
            return .failed("not a readable photo")
        }
        await env.tvShows.uploadScreenshot(ShowID(key: key), jpeg: jpeg)
        return .added(.tvShows)
    }
}
