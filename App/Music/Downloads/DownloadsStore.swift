import Foundation
import NowfrogCore
import Observation
import os
import UIKit

/// Download state for SwiftUI (SF `state/downloads.ts`). The downloader's events arrive in order through one stream
/// and update one small observable model per track, so a progress step redraws only that track's ring; collection
/// marks, exclusions and the queue pause are observed separately. Commands show the same toasts as SF.
@MainActor
@Observable
final class DownloadsStore {
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "downloads")

    /// One track's download, observed by its row badge and menu.
    @MainActor
    @Observable
    final class TrackModel {
        fileprivate(set) var status: DownloadStatus?
        /// 0…1 while downloading.
        fileprivate(set) var fraction: Double = 0
    }

    struct CollectionView: Equatable {
        var state: CollectionDownloadState
        var fraction: Double
        static let none = CollectionView(state: .none, fraction: 0)
    }

    private(set) var pause = DownloadPause(reason: nil)
    /// Downloaded collections ("kind\0id") with the tracks the user excluded from each.
    private(set) var collections: [String: Set<String>] = [:]
    /// Bumped when downloads are added or removed (Library › Downloaded and Settings reread).
    private(set) var listVersion = 0

    @ObservationIgnored let downloader: Downloader
    @ObservationIgnored private let library: MusicLibrary
    @ObservationIgnored private let toast: ToastCenter
    @ObservationIgnored private var tracks: [String: TrackModel] = [:]
    @ObservationIgnored private var subscription: DownloadSubscription?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var collectionsReload: Task<Void, Never>?
    /// Tracks downloading now; while any is, iOS is asked for background time so the part in flight can finish when
    /// the phone locks (SF uses a background session; see the M4 ruling).
    @ObservationIgnored private var active: Set<String> = []
    /// Status events received per track: a snapshot read never overwrites a track that changed while it was reading.
    @ObservationIgnored private var statusEvents: [String: Int] = [:]
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(downloader: Downloader, library: MusicLibrary, toast: ToastCenter) {
        self.downloader = downloader
        self.library = library
        self.toast = toast
        let (stream, cont) = AsyncStream<DownloadEvent>.makeStream()
        subscription = downloader.subscribe { cont.yield($0) }
        pump = Task { [weak self] in
            for await e in stream { self?.apply(e) }
        }
    }

    /// Fills the models from the database once the downloader has loaded (start() emits no events for that).
    func loadSnapshot() async {
        do {
            let seen = statusEvents
            let records = try await library.downloads()
            let fresh = { (id: String) in self.statusEvents[id] == seen[id] }
            for (id, m) in tracks where fresh(id) { m.status = nil; m.fraction = 0 }
            for r in records where fresh(r.track.id) { model(r.track.id).status = r.status }
            for (id, m) in tracks where m.status == .downloading {
                if let p = await downloader.trackProgress(id), p.totalBytes > 0 { m.fraction = Double(p.bytesWritten) / Double(p.totalBytes) }
            }
            await reloadCollections()
            pause = DownloadPause(reason: await downloader.pauseReason(), missingBytes: await downloader.missingSpaceBytes())
            listVersion += 1
        } catch {
            Self.log.error("snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    func model(_ trackId: String) -> TrackModel {
        if let m = tracks[trackId] { return m }
        let m = TrackModel()
        tracks[trackId] = m
        return m
    }

    private func apply(_ e: DownloadEvent) {
        switch e {
        case let .status(id, status):
            statusEvents[id, default: 0] += 1
            let m = model(id)
            m.status = status
            // a new download starts from an empty ring (a late progress event of a cancelled job may be left over)
            m.fraction = 0
            if status == .downloading { active.insert(id) } else { active.remove(id) }
            updateBackgroundTime()
            if status == nil || status == .queued || status == .done { listVersion += 1 }
            // removing a track of a downloaded collection excludes it (R22)
            if status == nil { scheduleCollectionsReload() }
        case let .progress(id, written, total):
            let m = model(id)
            m.fraction = total > 0 ? min(1, Double(written) / Double(total)) : 0
        case .collection:
            scheduleCollectionsReload()
            listVersion += 1
        case let .paused(reason, missing):
            pause = DownloadPause(reason: reason, missingBytes: reason == .space ? missing : nil)
        }
    }

    private func updateBackgroundTime() {
        if !active.isEmpty, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
                MainActor.assumeIsolated { self?.endBackgroundTime() }
            }
        } else if active.isEmpty {
            endBackgroundTime()
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func scheduleCollectionsReload() {
        collectionsReload?.cancel()
        collectionsReload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            await self?.reloadCollections()
        }
    }

    private func reloadCollections() async {
        guard let rows = try? await library.downloadedCollections() else { return }
        var next: [String: Set<String>] = [:]
        for r in rows { next["\(r.kind)\u{0}\(r.id)"] = Set(r.excludedTrackIds) }
        if next != collections { collections = next }
    }

    // MARK: reading

    func isCollectionDownloaded(_ kind: CollectionKind, _ id: String) -> Bool { collections["\(kind.rawValue)\u{0}\(id)"] != nil }

    /// Collection state from its current tracks (no duplicates), without the excluded ones (SF collectionSnapshot).
    func collectionView(_ kind: CollectionKind, _ id: String, trackIds: [String]) -> CollectionView {
        guard let excluded = collections["\(kind.rawValue)\u{0}\(id)"] else { return .none }
        let counted = trackIds.filter { !excluded.contains($0) }
        let statuses = counted.map { model($0).status }
        let state = DownloadView.collectionState(downloaded: true, statuses)
        switch state {
        case let .downloading(done, total), let .incomplete(done, total, _):
            var partial = 0.0
            for id in counted where model(id).status == .downloading { partial += model(id).fraction }
            let f = DownloadView.fraction(done: done, total: total, partial: partial)
            return CollectionView(state: state, fraction: ((f * 100) + 0.5).rounded(.down) / 100)
        default:
            return CollectionView(state: state, fraction: 1)
        }
    }

    // MARK: commands (SF state/downloads.ts)

    private func run(_ failure: String, _ work: @escaping () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch {
            Self.log.error("\(error.localizedDescription, privacy: .public)")
            toast.show(SFText.t(failure), symbol: "exclamationmark.triangle")
            return false
        }
    }

    func downloadTrack(_ track: Track) {
        Task {
            if await run("toast.download.failed", { try await self.downloader.enqueueTracks([track]) }) {
                toast.show(SFText.t("toast.download.started", ["title": .string(track.title)]), symbol: "arrow.down.circle")
            }
            scheduleCollectionsReload()
        }
    }

    func removeTrackDownload(_ track: Track) {
        Task {
            if await run("toast.download.removeFailed", { try await self.downloader.remove(track.id) }) {
                toast.show(SFText.t("toast.download.removed", ["title": .string(track.title)]), symbol: "trash")
            }
        }
    }

    func retryTrackDownload(_ track: Track) {
        Task {
            if await run("toast.download.retryFailed", { try await self.downloader.retry(track.id) }) {
                toast.show(SFText.t("toast.download.requeued", ["title": .string(track.title)]), symbol: "arrow.clockwise")
            }
        }
    }

    /// `prepare` (e.g. saving the album to the library) runs first; if it fails nothing is queued.
    func downloadCollection(_ kind: CollectionKind, _ id: String, _ tracks: [Track], prepare: (() async throws -> Void)? = nil) {
        Task {
            _ = await run("toast.download.startFailed", {
                try await prepare?()
                try await self.downloader.enqueueCollection(kind, id, tracks)
            })
            await reloadCollections()
        }
    }

    func removeCollectionDownload(_ kind: CollectionKind, _ id: String) {
        Task {
            _ = await run("toast.download.removeManyFailed", { try await self.downloader.removeCollection(kind, id) })
            await reloadCollections()
        }
    }

    /// Settings › Remove All Downloads. True when it worked (on error the toast is already shown).
    func removeAll() async -> Bool {
        let ok = await run("toast.download.removeManyFailed", { try await self.downloader.removeAll() })
        await loadSnapshot()
        return ok
    }
}
