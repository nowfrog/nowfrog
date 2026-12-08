import Foundation

public struct ArtworkDownload: Equatable, Sendable {
    public var url: String
    public var fileName: String
    public init(url: String, fileName: String) { self.url = url; self.fileName = fileName }
}

public struct ArtworkPlan: Equatable, Sendable {
    /// Artwork to download (network URL at 1200 px) and its file name.
    public var download: [ArtworkDownload] = []
    /// Files no downloaded track uses any more, and leftovers of interrupted downloads.
    public var remove: [String] = []
}

public enum OfflineLyricsResult: Sendable { case ready, error }

public struct OfflineExtrasDeps: Sendable {
    public var doneTracks: @Sendable () async throws -> [Track]
    public var listArtwork: @Sendable () -> [String]
    public var downloadArtwork: @Sendable (_ url: String, _ fileName: String) async throws -> Void
    public var removeArtwork: @Sendable (_ fileName: String) throws -> Void
    /// Caches the track's lyrics if absent: `ready` = cached (also "none"/"instrumental"), `error` = no network.
    public var cacheLyrics: @Sendable (Track) async throws -> OfflineLyricsResult
    public var onError: (@Sendable (Error) -> Void)?
    public init(doneTracks: @escaping @Sendable () async throws -> [Track], listArtwork: @escaping @Sendable () -> [String],
                downloadArtwork: @escaping @Sendable (String, String) async throws -> Void,
                removeArtwork: @escaping @Sendable (String) throws -> Void,
                cacheLyrics: @escaping @Sendable (Track) async throws -> OfflineLyricsResult,
                onError: (@Sendable (Error) -> Void)? = nil) {
        self.doneTracks = doneTracks; self.listArtwork = listArtwork; self.downloadArtwork = downloadArtwork
        self.removeArtwork = removeArtwork; self.cacheLyrics = cacheLyrics; self.onError = onError
    }
}

/// Extras of downloaded tracks for offline listening (SF `core/downloads/offlineExtras.ts`): artwork (one file per
/// image) and lyrics (in the library's cache). One at a time; stops at the first network error.
public actor OfflineExtras {
    private let deps: OfflineExtrasDeps
    private var lyricsDone = Set<String>()

    public init(deps: OfflineExtrasDeps) { self.deps = deps }

    public static func planArtwork(tracks: [Track], files: [String]) -> ArtworkPlan {
        var wanted: [(String, String)] = []
        var names = Set<String>()
        for t in tracks {
            guard let url = t.artworkUrl, !url.isEmpty else { continue }
            let name = ArtworkSize.fileName(url)
            if names.insert(name).inserted { wanted.append((name, ArtworkSize.remote(url, ArtworkSize.large))) }
        }
        let present = Set(files)
        return ArtworkPlan(
            download: wanted.filter { !present.contains($0.0) }.map { ArtworkDownload(url: $0.1, fileName: $0.0) },
            remove: files.filter { !names.contains($0) && ($0.hasSuffix(ArtworkSize.fileExtension) || $0.hasSuffix(".tmp")) })
    }

    /// Removes unused artwork, downloads the missing one, then caches lyrics; lyrics already settled this session
    /// are not checked again.
    public func sync() async {
        let tracks: [Track]
        do { tracks = try await deps.doneTracks() } catch { deps.onError?(error); return }
        let plan = Self.planArtwork(tracks: tracks, files: deps.listArtwork())
        for name in plan.remove {
            do { try deps.removeArtwork(name) } catch { deps.onError?(error) }
        }
        for item in plan.download {
            do { try await deps.downloadArtwork(item.url, item.fileName) } catch { deps.onError?(error); break }
        }
        for t in tracks where !lyricsDone.contains(t.id) {
            var result = OfflineLyricsResult.error
            do { result = try await deps.cacheLyrics(t) } catch { deps.onError?(error) }
            if result == .error { break }
            lyricsDone.insert(t.id)
        }
    }
}
