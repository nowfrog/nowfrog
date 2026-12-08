import Foundation

/// Keeps `Documents/Music/library.json` (Spotifrog backup format) in step with the music library, so the library
/// travels with the nowfrog R2 backup like every other file in Documents. An empty library never overwrites the file
/// (a fresh install must not erase the backup it is about to restore); an unchanged library is not written again.
public actor LibraryAutoBackup {
    public static let fileName = "library.json"

    public enum Outcome: Equatable, Sendable { case written, unchanged, skippedEmpty }

    private let snapshot: @Sendable () async throws -> LibrarySnapshot
    private let write: @Sendable (Data) throws -> Void
    private let now: @Sendable () -> Date
    private var last: LibrarySnapshot?

    public init(snapshot: @escaping @Sendable () async throws -> LibrarySnapshot,
                write: @escaping @Sendable (Data) throws -> Void,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.snapshot = snapshot
        self.write = write
        self.now = now
    }

    public func save() async throws -> Outcome {
        let s = try await snapshot()
        if SpotifrogBackup.isEmpty(s) { return .skippedEmpty }
        if s == last { return .unchanged }
        try write(SpotifrogBackup.serialize(s, createdAt: now()))
        last = s
        return .written
    }

    /// The library to import at launch: only into an empty library, from a readable file that has something in it
    /// (the file came back with a restore from the nowfrog backup).
    public static func restoreCandidate(libraryIsEmpty: Bool, file: Data?) -> LibrarySnapshot? {
        guard libraryIsEmpty, let file, case .success(let s) = SpotifrogBackup.parse(file), !SpotifrogBackup.isEmpty(s)
        else { return nil }
        return s
    }
}
