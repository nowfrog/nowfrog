import Foundation
import NowfrogCore
import Observation

/// Offline artwork of downloaded tracks (SF `offlineExtras` + `artworkFiles`): one 1200 px file per image in
/// Application Support/music/artwork, named by `ArtworkSize.fileName` (the same for every size of an image). The set
/// of present files is kept in memory so `SFArtwork` can pick the local file without touching the disk per frame.
@MainActor
@Observable
final class OfflineArtwork {
    static let shared = OfflineArtwork()

    @ObservationIgnored private(set) var folder: DownloadFolder?
    /// Observed: a cover saved while a page is open replaces the network image at once.
    private var present: Set<String> = []

    func attach(_ folder: DownloadFolder) {
        self.folder = folder
        refresh()
    }

    func refresh() {
        present = Set(((try? folder?.list()) ?? []).filter { $0.hasSuffix(ArtworkSize.fileExtension) })
    }

    func added(_ fileName: String) { present.insert(fileName) }
    func removed(_ fileName: String) { present.remove(fileName) }

    /// `ArtworkSize.atSize(_:_:local:)` hook: the file URL when the image is on disk.
    func local(_ fileName: String) -> String? {
        guard present.contains(fileName), let folder else { return nil }
        return folder.file(fileName).absoluteString
    }

    /// Downloads `url` into `<fileName>.tmp`, then renames it (an interrupted download never leaves a broken image).
    nonisolated static func download(_ url: String, to fileName: String, in folder: DownloadFolder, session: URLSession = .shared) async throws {
        guard let u = URL(string: url) else { throw DownloadError(kind: .error, message: "Bad artwork URL") }
        let (data, response) = try await session.data(from: u)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status), !data.isEmpty else { throw RangeDownloadError.status(status) }
        let tmp = fileName + ".tmp"
        try folder.write(tmp, data)
        try folder.rename(tmp, fileName)
        try? folder.excludeFromBackup(fileName)
    }
}
