import Foundation

/// A file the Worker keeps for one command (a photo Claude sent): `{fileId, mime, bytes}` in the command's args, the
/// bytes in the Worker's private staging area (`commands/files/<fileId>`, behind the app token) until the phone took
/// them. Contract: worker/src/staged-files.ts.
public struct StagedFileRef: Decodable, Equatable, Sendable {
    public let fileId: String
    public let mime: String?
    public let bytes: Int?

    public init(fileId: String, mime: String? = nil, bytes: Int? = nil) {
        self.fileId = fileId
        self.mime = mime
        self.bytes = bytes
    }

    /// A UUID, as the Worker makes them: the id becomes part of the address.
    public var isValid: Bool { UUID(uuidString: fileId) != nil }
}

/// Downloads and deletes the staged files of commands (the app: the nowfrog Worker with the app token).
public protocol ClaudeCommandFiles: Sendable {
    func download(_ fileId: String) async throws -> Data
    func delete(_ fileId: String) async throws
}

/// The staged files on the nowfrog Worker: `GET` / `DELETE commands/files/<id>`.
public struct WorkerCommandFiles: ClaudeCommandFiles {
    public let api: APIClient

    public init(api: APIClient) {
        self.api = api
    }

    public func download(_ fileId: String) async throws -> Data {
        try await api.raw("GET", "commands/files/\(fileId)", body: nil, headers: ["Accept": "*/*"]).body
    }

    public func delete(_ fileId: String) async throws {
        _ = try await api.raw("DELETE", "commands/files/\(fileId)", body: nil, headers: [:])
    }
}

extension ClaudeCommandHandlers {
    /// The largest file the Worker stages (10 MB); anything bigger is not what Claude sent.
    static let stagedFileMax = 10 * 1024 * 1024

    /// Downloads a staged file, hands it to `apply`, then deletes it from the Worker whatever happened: a command
    /// is never applied twice, so a file left there would only wait for the Worker's sweep. Fails with a short
    /// reason when the file cannot be had (no Worker, already gone, too big).
    static func withStagedFile<T: Sendable>(_ ref: StagedFileRef, _ ctx: ClaudeCommandContext,
                                            _ apply: (Data) async throws -> T) async throws -> T {
        guard ref.isValid else { throw ClaudeCommandError.badArgument("bad fileId") }
        guard let files = ctx.files else { throw ClaudeCommandError.failed("the photo could not be downloaded (not connected to the nowfrog server)") }
        let data: Data
        do {
            data = try await files.download(ref.fileId)
        } catch APIError.rejected(let status, _) where status == 404 || status == 410 {
            throw ClaudeCommandError.failed("the photo is no longer on the nowfrog server; send it again")
        } catch {
            try? await files.delete(ref.fileId)
            throw ClaudeCommandError.failed("the photo could not be downloaded: \(ClaudeCommandApplier.reason(error))")
        }
        do {
            guard !data.isEmpty, data.count <= stagedFileMax else { throw ClaudeCommandError.failed("the photo is empty or over 10 MB") }
            let out = try await apply(data)
            try? await files.delete(ref.fileId)
            return out
        } catch {
            try? await files.delete(ref.fileId)
            throw error
        }
    }
}
