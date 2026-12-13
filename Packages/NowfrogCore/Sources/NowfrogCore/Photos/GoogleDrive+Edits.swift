import Foundation

/// Writes and removes edit files on Drive (`<library>/.nowfrog/edits/<id>.json` and `<id>.jpg`; `GoogleDriveClient`, a
/// fake in tests). A missing file is not an error when removing.
public protocol PhotoEditDrive: Sendable {
    func uploadEdit(name: String, data: Data, mimeType: String) async throws
    func trashEdit(name: String) async throws
}

extension GoogleDriveClient: PhotoEditDrive {
    static let uploadAPI = "https://www.googleapis.com/upload/drive/v3/files"
    static let editsPath = [".nowfrog", "edits"]

    /// `<photo id>.json` or `<photo id>.jpg`, nothing else (no folders, no `..`).
    public static func isEditFileName(_ name: String) -> Bool {
        for ext in [".json", ".jpg"] where name.hasSuffix(ext) {
            return PhotoEdit.isSafeID(String(name.dropLast(ext.count)))
        }
        return false
    }

    /// `.nowfrog/edits`, resolved now, strictly under the library folder: each level must be exactly one folder whose
    /// parent is the level above. Missing levels are created when `create`, else nil.
    func editsFolder(create: Bool) async throws -> String? {
        var parent = try await libraryRoot()
        for name in Self.editsPath {
            let found = try await children(parent, named: name, foldersOnly: true)
            guard found.count <= 1 else { throw GoogleDriveError.ambiguous(Self.editsPath.joined(separator: "/")) }
            if let f = found.first {
                guard f.mimeType == Self.folderType, f.parents?.contains(parent) == true, f.id != parent else {
                    throw GoogleDriveError.notInArchive(name)
                }
                parent = f.id
            } else if create {
                parent = try await createFolder(name, in: parent)
            } else {
                return nil
            }
        }
        return parent
    }

    private func createFolder(_ name: String, in parent: String) async throws -> String {
        struct Created: Decodable { let id: String }
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "mimeType": Self.folderType, "parents": [parent]])
        let url = URL(string: "\(Self.api)?fields=id")!
        let r = try await authorized {
            HTTPRequest(method: "POST", url: url, headers: ["Authorization": "Bearer \($0)", "Content-Type": "application/json",
                                                            "Accept": "application/json"], body: body)
        }
        try Self.checkWrite(r)
        guard let id = try? JSONDecoder().decode(Created.self, from: r.body).id, !id.isEmpty else { throw GoogleDriveError.http(r.status) }
        return id
    }

    static func checkWrite(_ r: HTTPResponse) throws {
        switch r.status {
        case 200, 201: return
        case 403 where isScopeError(r.body): throw GoogleDriveError.needsReconnect
        default: throw GoogleDriveError.http(r.status)
        }
    }

    /// The files named `name` in the edits folder (checked: not folders, parent is the folder).
    private func editFiles(_ name: String, in folder: String) async throws -> [String] {
        let files = try await children(folder, named: name, foldersOnly: false)
        return try files.map { f in
            guard f.mimeType != Self.folderType, f.parents?.contains(folder) == true, f.id != folder else {
                throw GoogleDriveError.notInArchive(name)
            }
            return f.id
        }
    }

    /// Creates or replaces `.nowfrog/edits/<name>` (a resumable upload: one request opens the session, one sends the
    /// bytes). Needs the full `drive` scope (the same incremental consent as deleting).
    public func uploadEdit(name: String, data: Data, mimeType: String) async throws {
        guard Self.isEditFileName(name) else { throw GoogleDriveError.notInArchive(name) }
        try await requireTrashScope()
        guard let folder = try await editsFolder(create: true) else { throw GoogleDriveError.notFound(name) }
        let existing = try await editFiles(name, in: folder)
        guard existing.count <= 1 else { throw GoogleDriveError.ambiguous(".nowfrog/edits/" + name) }
        let start: URL
        let method: String
        let meta: [String: Any]
        if let id = existing.first {
            start = URL(string: "\(Self.uploadAPI)/\(PathEncoding.encodeSegments(id))?uploadType=resumable")!
            method = "PATCH"
            meta = ["mimeType": mimeType]
        } else {
            start = URL(string: "\(Self.uploadAPI)?uploadType=resumable")!
            method = "POST"
            meta = ["name": name, "mimeType": mimeType, "parents": [folder]]
        }
        let body = try JSONSerialization.data(withJSONObject: meta)
        let opened = try await authorized {
            HTTPRequest(method: method, url: start, headers: ["Authorization": "Bearer \($0)", "Content-Type": "application/json; charset=UTF-8",
                                                              "X-Upload-Content-Type": mimeType, "X-Upload-Content-Length": String(data.count)],
                        body: body)
        }
        try Self.checkWrite(opened)
        guard let loc = opened.headers.first(where: { $0.key.lowercased() == "location" })?.value, let session = URL(string: loc),
              session.scheme == "https", session.host == "www.googleapis.com" else {
            throw GoogleDriveError.http(opened.status)
        }
        let sent = try await authorized {
            HTTPRequest(method: "PUT", url: session, headers: ["Authorization": "Bearer \($0)", "Content-Type": mimeType], body: data)
        }
        try Self.checkWrite(sent)
    }

    /// Moves `.nowfrog/edits/<name>` to the Drive trash (every copy of that name in the folder); nothing there is fine.
    public func trashEdit(name: String) async throws {
        guard Self.isEditFileName(name) else { throw GoogleDriveError.notInArchive(name) }
        try await requireTrashScope()
        guard let folder = try await editsFolder(create: false) else { return }
        for id in try await editFiles(name, in: folder) {
            try await trash(fileID: id)
        }
    }
}
