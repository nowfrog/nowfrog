import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import NowfrogCore

/// Photos and videos picked in Photos, read as their original files (IMG_1234.HEIC, IMG_1234.MOV): no re-encoding,
/// so quality and metadata stay. The copy lives in a temporary folder until Saved has its own.
struct SavedPickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            SavedPickedMovie(url: try SavedImport.copyToTemp(received.file))
        }
    }
}

struct SavedPickedImage: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            SavedPickedImage(url: try SavedImport.copyToTemp(received.file))
        }
    }
}

/// Helpers of the "+" imports (Photo or Video, File).
enum SavedImport {
    static var tempRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("saved-picked", isDirectory: true) }

    /// The picker's file is gone once its handler returns: copied into a folder of its own, keeping its name.
    nonisolated static func copyToTemp(_ source: URL) throws -> URL {
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    /// A temporary copy of `data` under `name` (made safe for a folder).
    nonisolated static func write(_ data: Data, named name: String) throws -> URL {
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(SavedFileName.safe(name, fallbackExt: "dat"))
        try data.write(to: target, options: .atomic)
        return target
    }

    /// `source` under `name` in a temporary folder: a hard link (no second copy of a big video), else a copy.
    nonisolated static func named(_ source: URL, _ name: String) throws -> URL {
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(SavedFileName.safe(name, fallbackExt: source.pathExtension.isEmpty ? "dat" : source.pathExtension))
        do {
            try FileManager.default.linkItem(at: source, to: target)
        } catch {
            try FileManager.default.copyItem(at: source, to: target)
        }
        return target
    }

    /// Removes a temporary copy (and its folder).
    nonisolated static func discard(_ copy: URL) {
        try? FileManager.default.removeItem(at: copy.deletingLastPathComponent())
    }

    /// A file chosen in Files may sit only in iCloud: a coordinated read downloads it first. Returns the address to
    /// read (the same file, or where the coordinator says it is). Blocks while downloading: call off the main actor.
    nonisolated static func materialize(_ url: URL) throws -> URL {
        var coordinatorError: NSError?
        var readable = url
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinatorError) { real in
            readable = real
        }
        if let coordinatorError { throw coordinatorError }
        return readable
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
