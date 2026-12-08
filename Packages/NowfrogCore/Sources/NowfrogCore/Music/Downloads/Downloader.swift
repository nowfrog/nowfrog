import Foundation

/*
 * Offline downloader (SF `platform/downloader.ts`). Only the orchestration: folder, native download tasks, free
 * space and timers come from the app through `DownloaderDeps` (tests use fakes).
 *
 * Per track: getStream → DownloadParts.split (≤ 8 MiB) → one Range request per part into `<id>.m4a.partN` → merge
 * into part 0 → size check (= contentLength) → rename to `<id>.m4a` → excludeFromBackup → `done`. Parts are always
 * deleted, on success and on error. Decisions (which tracks to start, attempts, network or space pauses) are in
 * DownloadScheduler.
 */

/// The downloads folder, by file name (never paths in the database).
public struct DownloadFs: Sendable {
    /// File names in the folder.
    public var list: @Sendable () throws -> [String]
    /// Size in bytes, nil when the file is missing.
    public var size: @Sendable (_ name: String) -> Int?
    /// Deletes the file; no error when it is missing.
    public var remove: @Sendable (_ name: String) throws -> Void
    /// Appends the content of `source` at the end of `target`.
    public var append: @Sendable (_ target: String, _ source: String) async throws -> Void
    /// Writes (replacing) the file.
    public var write: @Sendable (_ name: String, _ bytes: Data) async throws -> Void
    /// Renames, replacing the destination if it exists.
    public var rename: @Sendable (_ from: String, _ to: String) throws -> Void

    public init(list: @escaping @Sendable () throws -> [String], size: @escaping @Sendable (String) -> Int?,
                remove: @escaping @Sendable (String) throws -> Void,
                append: @escaping @Sendable (String, String) async throws -> Void,
                write: @escaping @Sendable (String, Data) async throws -> Void,
                rename: @escaping @Sendable (String, String) throws -> Void) {
        self.list = list; self.size = size; self.remove = remove; self.append = append; self.write = write; self.rename = rename
    }
}

/// A Range request (inclusive bounds) to save in the folder's file `fileName`. Cancellation is the calling Task's:
/// a removed track cancels its job, and `downloadPart` must then throw (URLSession's async APIs do).
public struct PartRequest: Sendable {
    public let url: String
    public let fileName: String
    public let start: Int
    public let end: Int
    /// Bytes of this part written so far.
    public let onProgress: @Sendable (_ bytesWritten: Int) -> Void

    public init(url: String, fileName: String, start: Int, end: Int, onProgress: @escaping @Sendable (Int) -> Void) {
        self.url = url; self.fileName = fileName; self.start = start; self.end = end; self.onProgress = onProgress
    }
}

/// What the downloader needs from the library (SF DownloaderLibrary); MusicLibrary conforms.
public protocol DownloaderLibrary: Sendable {
    func addDownloads(_ tracks: [Track], single: Bool) async throws
    func setDownloadStatus(_ trackId: String, _ status: DownloadStatus, fileName: String?, bytes: Int64?) async throws
    func downloads(status: DownloadStatus?) async throws -> [DownloadRecord]
    func removeDownload(_ trackId: String) async throws
    func markCollectionDownloaded(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws
    func unmarkCollection(_ kind: CollectionKind, _ id: String) async throws
    func downloadedCollections() async throws -> [DownloadedCollection]
    func setTrackExcluded(_ trackId: String, _ excluded: Bool) async throws
}

extension MusicLibrary: DownloaderLibrary {}

public struct DownloaderDeps: Sendable {
    /// Cancellable timer: `fire` after `ms`; returns the cancel.
    public typealias SetTimer = @Sendable (_ fire: @escaping @Sendable () -> Void, _ ms: Int64) -> @Sendable () -> Void

    public var library: any DownloaderLibrary
    public var fs: DownloadFs
    /// Downloads a part; throws an error (classified by DownloadScheduler.failureKind) or when the Task is cancelled.
    public var downloadPart: @Sendable (PartRequest) async throws -> Void
    /// Audio URL and length (without a length the download fails).
    public var getStream: @Sendable (_ trackId: String) async throws -> (url: String, contentLength: Int?)
    /// Free bytes on the phone (nil or non-finite = unknown: the space check is skipped; a throw counts as unknown).
    public var availableBytes: @Sendable () throws -> Double?
    /// Excludes the file from the iCloud backup; when it fails the download stays valid.
    public var excludeFromBackup: @Sendable (_ fileName: String) async throws -> Void
    /// Bytes of the track already in memory (just played): written without network.
    public var bytesInMemory: (@Sendable (_ trackId: String) -> Data?)?
    /// Clock in ms.
    public var now: @Sendable () -> Int64
    public var setTimer: SetTimer
    /// Non-fatal errors (log).
    public var onError: @Sendable (Error) -> Void

    public init(library: any DownloaderLibrary, fs: DownloadFs,
                downloadPart: @escaping @Sendable (PartRequest) async throws -> Void,
                getStream: @escaping @Sendable (String) async throws -> (url: String, contentLength: Int?),
                availableBytes: @escaping @Sendable () throws -> Double?,
                excludeFromBackup: @escaping @Sendable (String) async throws -> Void,
                bytesInMemory: (@Sendable (String) -> Data?)? = nil,
                now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                setTimer: SetTimer? = nil,
                onError: @escaping @Sendable (Error) -> Void = { _ in }) {
        self.library = library; self.fs = fs; self.downloadPart = downloadPart; self.getStream = getStream
        self.availableBytes = availableBytes; self.excludeFromBackup = excludeFromBackup; self.bytesInMemory = bytesInMemory
        self.now = now; self.onError = onError
        self.setTimer = setTimer ?? { fire, ms in
            let task = Task {
                try? await Task.sleep(for: .milliseconds(max(0, ms)))
                if !Task.isCancelled { fire() }
            }
            return { task.cancel() }
        }
    }
}

public enum DownloadEvent: Equatable, Sendable {
    /// `status` nil: download removed.
    case status(trackId: String, status: DownloadStatus?)
    case progress(trackId: String, bytesWritten: Int, totalBytes: Int)
    case collection(kind: CollectionKind, id: String, downloaded: Bool)
    /// Queue paused (`reason` nil = resumed). With `space`, `missingBytes` = bytes to free for the waiting track (if its
    /// size is known or estimated).
    case paused(reason: PauseReason?, missingBytes: Int64?)
}

/// Returned by `subscribe`, to unsubscribe.
public struct DownloadSubscription: Hashable, Sendable {
    let id: UUID
}

/// Offline downloader (SF createDownloader). State operations (start, enqueues, removals) run one at a time in call
/// order, as SF's `serial()` chain; downloads run outside the chain. Events are delivered synchronously to listeners,
/// from the actor (progress: from the `downloadPart` caller's thread).
public actor Downloader: SyncDownloader {
    /// Progress events per track: at most one every 250 ms (4 per second).
    static let progressIntervalMs: Int64 = 250

    private final class Item {
        let track: Track
        var status: DownloadStatus
        var single: Bool
        var fileName: String?
        /// Real size, known after the first getStream: the space check uses it instead of the estimate.
        var contentLength: Int?
        init(track: Track, status: DownloadStatus, single: Bool, fileName: String? = nil) {
            self.track = track; self.status = status; self.single = single; self.fileName = fileName
        }
    }

    private final class Collection {
        let kind: CollectionKind
        let id: String
        /// Every track, excluded ones too.
        var trackIds: [String]
        /// Tracks excluded by the user (R22): not downloaded and not counted.
        var excluded: Set<String>
        init(kind: CollectionKind, id: String, trackIds: [String], excluded: Set<String>) {
            self.kind = kind; self.id = id; self.trackIds = trackIds; self.excluded = excluded
        }
        /// The track is in the collection and not excluded.
        func counts(_ trackId: String) -> Bool { trackIds.contains(trackId) && !excluded.contains(trackId) }
    }

    /// A running download. `written`/`total`/throttle are touched by the progress callback off the actor (lock);
    /// `cancelled`/`task` only on the actor.
    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var _written = 0
        private var _total: Int
        private var lastProgressAt: Int64?
        var cancelled = false
        var task: Task<Void, Never>?
        init(total: Int) { _total = total }

        var written: Int {
            get { lock.withLock { _written } }
            set { lock.withLock { _written = newValue } }
        }
        var total: Int {
            get { lock.withLock { _total } }
            set { lock.withLock { _total = newValue } }
        }
        var remaining: Int { lock.withLock { max(0, _total - _written) } }

        /// Records the bytes written; returns the event to emit unless throttled.
        func progress(_ trackId: String, _ written: Int, now: Int64) -> DownloadEvent? {
            lock.withLock {
                _written = written
                if let last = lastProgressAt, now - last < Downloader.progressIntervalMs { return nil }
                lastProgressAt = now
                return .progress(trackId: trackId, bytesWritten: written, totalBytes: _total)
            }
        }
    }

    /// Listeners, callable from any thread.
    private final class Hub: @unchecked Sendable {
        private let lock = NSLock()
        private var listeners: [(UUID, @Sendable (DownloadEvent) -> Void)] = []
        func add(_ id: UUID, _ l: @escaping @Sendable (DownloadEvent) -> Void) { lock.withLock { listeners.append((id, l)) } }
        func remove(_ id: UUID) { lock.withLock { listeners.removeAll { $0.0 == id } } }
        func emit(_ e: DownloadEvent) {
            for (_, l) in lock.withLock({ listeners }) { l(e) }
        }
    }

    /// Timer firings hop onto the actor in a Task: kept here so `idle()` waits for them (SF runs pump synchronously).
    private final class Hops: @unchecked Sendable {
        private let lock = NSLock()
        private var tasks: [UUID: Task<Void, Never>] = [:]
        func run(_ body: @escaping @Sendable () async -> Void) {
            let id = UUID()
            lock.withLock {
                tasks[id] = Task {
                    await body()
                    self.lock.withLock { _ = self.tasks.removeValue(forKey: id) }
                }
            }
        }
        var pending: [Task<Void, Never>] { lock.withLock { Array(tasks.values) } }
    }

    /// Not enough space for the real size: the track goes back to the queue without using attempts.
    private struct NoSpaceError: Error { let missingBytes: Int64 }

    private let deps: DownloaderDeps
    private var library: any DownloaderLibrary { deps.library }
    private var fs: DownloadFs { deps.fs }
    private let hub = Hub()
    private let hops = Hops()

    private var items: [String: Item] = [:]
    /// Insertion order of `items` (a JS Map): the queue starts tracks in this order.
    private var itemOrder: [String] = []
    /// Insertion order kept (a JS Map): events follow it.
    private var collections: [Collection] = []
    private var active: [String: Job] = [:]
    private var scheduler = SchedulerState()
    private var started = false
    private var cancelTimer: (@Sendable () -> Void)?
    private var timerGeneration = 0
    /// Pause made public (`paused` event, pauseReason).
    private var paused: (reason: PauseReason, missingBytes: Int64?)?
    /// Tail of the operations chain.
    private var tail: Task<Void, Never>?

    public init(_ deps: DownloaderDeps) { self.deps = deps }

    // MARK: helpers

    private func now() -> Int64 { deps.now() }
    private func report(_ e: Error) { deps.onError(e) }
    private func emit(_ e: DownloadEvent) { hub.emit(e) }

    /// State operations one at a time, in call order (SF `serial`); a failed one does not stop the next.
    private func serial<T: Sendable>(_ op: @escaping @Sendable (isolated Downloader) async throws -> T) async throws -> T {
        let prev = tail
        let run = Task { () async throws -> T in
            await prev?.value
            return try await op(self)
        }
        tail = Task { _ = try? await run.value }
        return try await run.value
    }

    private func setItem(_ item: Item) {
        let id = item.track.id
        if items[id] == nil { itemOrder.append(id) }
        items[id] = item
    }

    private func deleteItem(_ id: String) {
        if items.removeValue(forKey: id) != nil { itemOrder.removeAll { $0 == id } }
    }

    private func collection(_ kind: CollectionKind, _ id: String) -> Collection? {
        collections.first { $0.kind == kind && $0.id == id }
    }

    /// Replaces in place (Map.set keeps the position) or appends.
    private func setCollection(_ c: Collection) {
        if let i = collections.firstIndex(where: { $0.kind == c.kind && $0.id == c.id }) { collections[i] = c } else { collections.append(c) }
    }

    private func deleteCollection(_ kind: CollectionKind, _ id: String) {
        collections.removeAll { $0.kind == kind && $0.id == id }
    }

    private func toCollection(_ c: DownloadedCollection) -> Collection? {
        guard let kind = CollectionKind(rawValue: c.kind) else {
            report(DownloadError(kind: .error, message: "Unknown collection kind \(c.kind)"))
            return nil
        }
        return Collection(kind: kind, id: c.id, trackIds: c.trackIds, excluded: Set(c.excludedTrackIds))
    }

    private func setStatus(_ item: Item, _ status: DownloadStatus) {
        if item.status == status { return }
        item.status = status
        emit(.status(trackId: item.track.id, status: status))
    }

    private func setPaused(_ next: (reason: PauseReason, missingBytes: Int64?)?) {
        if paused?.reason == next?.reason && paused?.missingBytes == next?.missingBytes { return }
        paused = next
        emit(.paused(reason: next?.reason, missingBytes: next?.missingBytes))
    }

    private func pauseForNoSpace(_ missing: Int64) {
        scheduler = DownloadScheduler.pauseForSpace(scheduler, now: now())
        setPaused((.space, missing > 0 ? missing : nil))
    }

    /// Free bytes; if the native side throws, unknown (the check is skipped).
    private func freeBytes() -> Double? {
        do { return try deps.availableBytes() } catch { report(error); return nil }
    }

    private func sizeOf(_ item: Item) -> Int64 {
        item.contentLength.map(Int64.init) ?? DownloadScheduler.estimateBytes(Double(item.track.durationSec))
    }

    private func wanted(_ trackId: String) -> Bool {
        if items[trackId]?.single == true { return true }
        return collections.contains { $0.counts(trackId) }
    }

    private func removeParts(_ fileName: String) {
        do {
            for name in try fs.list() where DownloadFiles.isPartFile(name) && name.hasPrefix("\(fileName).part") {
                try fs.remove(name)
            }
        } catch {
            report(error)
        }
    }

    // MARK: queue

    private func queuedIds() -> [String] {
        itemOrder.filter { items[$0]?.status == .queued && active[$0] == nil }
    }

    /// Bytes still to write of the running downloads (for the space check).
    private func reservedBytes() -> Int64 {
        active.values.reduce(0) { $0 + Int64($1.remaining) }
    }

    private func scheduleWake() {
        cancelTimer?()
        cancelTimer = nil
        guard let at = DownloadScheduler.nextWakeAt(scheduler, queuedIds(), now: now()) else { return }
        timerGeneration += 1
        let generation = timerGeneration
        let hops = self.hops
        cancelTimer = deps.setTimer({ [weak self] in
            guard let self else { return }
            hops.run { await self.timerFired(generation) }
        }, max(0, at - now()))
    }

    private func timerFired(_ generation: Int) {
        // a timer replaced after firing: the pump that replaced it already looked at the queue
        guard generation == timerGeneration else { return }
        cancelTimer = nil
        pump()
    }

    /// Starts the possible tracks and schedules the next check.
    private func pump() {
        guard started else { return }
        let t = now()
        let queued = queuedIds()
        if queued.isEmpty && active.isEmpty { setPaused(nil) } // nothing to download: no pause to show
        for id in DownloadScheduler.selectToStart(scheduler, queued, active: active.count, now: t) {
            guard let item = items[id] else { continue }
            let need = sizeOf(item) + reservedBytes()
            let free = freeBytes()
            if !DownloadScheduler.hasRoom(available: free, needed: need) {
                pauseForNoSpace(DownloadScheduler.missingBytes(available: free, needed: need))
                break
            }
            if paused?.reason == .space { setPaused(nil) }
            startJob(item)
        }
        scheduleWake()
    }

    private func startJob(_ item: Item) {
        let id = item.track.id
        let job = Job(total: Int(sizeOf(item)))
        active[id] = job
        setStatus(item, .downloading)
        job.task = Task { await self.runJobAndPump(item, job) }
    }

    private func runJobAndPump(_ item: Item, _ job: Job) async {
        await runJob(item, job)
        active[item.track.id] = nil
        pump()
    }

    private func checkCancelled(_ job: Job) throws {
        if job.cancelled { throw DownloadError(kind: .interrupted, message: "Download cancelled") }
    }

    /// Downloads the track into the final file; returns its size.
    private func fetchToFile(_ item: Item, _ job: Job, _ fileName: String) async throws -> Int {
        let id = item.track.id
        let first = DownloadFiles.partFileName(fileName, 0)
        if let memory = deps.bytesInMemory?(id) {
            try await fs.write(first, memory)
            try checkCancelled(job)
            let size = fs.size(first)
            guard size == memory.count else {
                throw DownloadError(kind: .error, message: "Written file of \(size ?? 0) bytes instead of \(memory.count)")
            }
            try fs.rename(first, fileName)
            return memory.count
        }

        let stream = try await deps.getStream(id)
        try checkCancelled(job)
        guard let total = stream.contentLength, total > 0 else { throw DownloadError(kind: .error, message: "Unknown track size") }
        item.contentLength = total
        job.total = total
        let others = reservedBytes() - Int64(total) // the job itself is already reserved with written = 0
        let need = Int64(total) + max(0, others)
        let free = freeBytes()
        if !DownloadScheduler.hasRoom(available: free, needed: need) {
            throw NoSpaceError(missingBytes: DownloadScheduler.missingBytes(available: free, needed: need))
        }

        var done = 0
        let hub = self.hub, now = deps.now
        for (i, range) in DownloadParts.split(contentLength: total).enumerated() {
            let part = DownloadFiles.partFileName(fileName, i)
            let base = done
            try await deps.downloadPart(PartRequest(url: stream.url, fileName: part, start: range.lowerBound, end: range.upperBound,
                                                    onProgress: { w in
                if let e = job.progress(id, base + w, now: now()) { hub.emit(e) }
            }))
            try checkCancelled(job)
            let expected = range.count
            let got = fs.size(part)
            guard got == expected else { throw DownloadError(kind: .error, message: "Part \(i): \(got ?? 0) bytes instead of \(expected)") }
            if i > 0 {
                try await fs.append(first, part)
                try fs.remove(part)
                try checkCancelled(job)
            }
            done += expected
            job.written = done
        }
        let size = fs.size(first)
        guard size == total else { throw DownloadError(kind: .error, message: "File of \(size ?? 0) bytes instead of \(total)") }
        try fs.rename(first, fileName)
        return total
    }

    private func runJob(_ item: Item, _ job: Job) async {
        let id = item.track.id
        let fileName = DownloadFiles.fileName(for: id)
        defer { removeParts(fileName) }
        do {
            try await library.setDownloadStatus(id, .downloading, fileName: nil, bytes: nil)
            let bytes = try await fetchToFile(item, job, fileName)
            if job.cancelled {
                try fs.remove(fileName)
                return
            }
            do {
                try await deps.excludeFromBackup(fileName)
            } catch {
                report(error) // not fatal: the file stays valid, at worst it ends up in the backup
            }
            // removed (and maybe queued again) during the exclusion: the new row must not become `done`
            if job.cancelled {
                try fs.remove(fileName)
                return
            }
            try await library.setDownloadStatus(id, .done, fileName: fileName, bytes: Int64(bytes))
            if job.cancelled {
                try fs.remove(fileName)
                return
            }
            scheduler = DownloadScheduler.recordSuccess(scheduler, id)
            item.fileName = fileName
            setStatus(item, .done)
            setPaused(nil)
        } catch {
            if job.cancelled { return }
            let status: DownloadStatus
            if let e = error as? NoSpaceError {
                pauseForNoSpace(e.missingBytes)
                status = .queued
            } else {
                report(error)
                let kind = DownloadScheduler.failureKind(error)
                let r = DownloadScheduler.recordFailure(scheduler, id, kind, now: now())
                // SF compares the pause object: recordFailure sets a new one exactly when the streak reaches the limit
                let pausedNow = kind == .interrupted && r.state.networkStreak >= DownloadScheduler.networkErrorsBeforePause
                scheduler = r.state
                status = r.status
                if pausedNow && r.state.pause?.reason == .network { setPaused((.network, nil)) }
            }
            do {
                try await library.setDownloadStatus(id, status, fileName: nil, bytes: nil)
            } catch {
                report(error)
            }
            if !job.cancelled { setStatus(item, status) }
        }
    }

    // MARK: state

    private func load() async throws {
        let rows = try await library.downloads(status: nil)
        for r in rows { setItem(Item(track: r.track, status: r.status, single: r.single, fileName: r.fileName)) }
        for c in try await library.downloadedCollections() {
            if let col = toCollection(c) { setCollection(col) }
        }
    }

    private func reconcileNow() async throws {
        let files: [String]?
        do { files = try fs.list() } catch { report(error); files = nil }
        let rows = itemOrder.compactMap { items[$0] }.map {
            ReconcileRow(trackId: $0.track.id, status: $0.status, fileName: $0.fileName, wanted: wanted($0.track.id))
        }
        guard let files else {
            // unreadable folder: which files are missing is unknown; only interrupted downloads go back to the queue
            for r in rows where r.status == .downloading && active[r.trackId] == nil { try await requeue(r.trackId) }
            return
        }
        let plan = DownloadFiles.planReconcile(rows: rows, files: files, active: Set(active.keys))
        for name in plan.deleteFiles {
            do { try fs.remove(name) } catch { report(error) }
        }
        for id in plan.removeRows {
            deleteItem(id)
            scheduler = DownloadScheduler.forget(scheduler, id)
            try await library.removeDownload(id)
            emit(.status(trackId: id, status: nil))
        }
        for id in plan.requeue { try await requeue(id) }
    }

    private func requeue(_ trackId: String) async throws {
        guard let item = items[trackId] else { return }
        try await library.setDownloadStatus(trackId, .queued, fileName: nil, bytes: nil)
        setStatus(item, .queued)
    }

    /// New tracks in memory (as addDownloads in the database): `failed` goes back to the queue, `single` turns on.
    private func addItems(_ tracks: [Track], single: Bool) {
        for t in tracks {
            guard let item = items[t.id] else {
                setItem(Item(track: t, status: .queued, single: single))
                emit(.status(trackId: t.id, status: .queued))
                continue
            }
            if single { item.single = true }
            if item.status == .failed {
                scheduler = DownloadScheduler.forget(scheduler, t.id)
                setStatus(item, .queued)
            }
        }
    }

    private func removeTrackNow(_ trackId: String) async throws {
        if let job = active[trackId] {
            job.cancelled = true
            job.task?.cancel()
        }
        let item = items[trackId]
        deleteItem(trackId)
        scheduler = DownloadScheduler.forget(scheduler, trackId)
        let fileName = item?.fileName ?? DownloadFiles.fileName(for: trackId)
        do { try fs.remove(fileName) } catch { report(error) }
        removeParts(fileName)
        try await library.removeDownload(trackId)
        // space freed: a space pause is no longer needed
        if scheduler.pause?.reason == .space { scheduler.pause = nil }
        if item != nil { emit(.status(trackId: trackId, status: nil)) }
    }

    /// Removes the collection (mark and exclusions) and its tracks' files, except singles or another collection's.
    private func removeCollectionNow(_ kind: CollectionKind, _ id: String) async throws {
        let prev = collection(kind, id)
        try await library.unmarkCollection(kind, id)
        guard let prev else { return }
        deleteCollection(kind, id)
        for t in prev.trackIds where !wanted(t) { try await removeTrackNow(t) }
        emit(.collection(kind: kind, id: id, downloaded: false))
    }

    // MARK: operations

    private func startNow() async throws {
        if started { return }
        try await load()
        try await reconcileNow()
        started = true
    }

    private func enqueueTracksNow(_ tracks: [Track]) async throws {
        // tracks excluded from downloaded collections go back into them (not single downloads, so removing the
        // collection takes them away with it); the others are single downloads
        let isExcludedAnywhere = { (t: String) in self.collections.contains { $0.excluded.contains(t) } }
        let back = tracks.filter { isExcludedAnywhere($0.id) }
        let singles = tracks.filter { !isExcludedAnywhere($0.id) }
        let backIds = DownloadView.uniqueTrackIds(back)
        let touched = collections.filter { c in backIds.contains { c.excluded.contains($0) } }
        // download rows first, then the exclusion: if addDownloads fails the track stays excluded (the collection does
        // not wait for a track that will not come); if setTrackExcluded fails, the reconcile at start removes the row
        // of a still excluded track
        try await library.addDownloads(singles, single: true)
        try await library.addDownloads(back, single: false)
        for t in backIds { try await library.setTrackExcluded(t, false) }
        for c in touched { for t in backIds { c.excluded.remove(t) } }
        addItems(singles, single: true)
        addItems(back, single: false)
        for c in touched { emit(.collection(kind: c.kind, id: c.id, downloaded: true)) }
    }

    private func enqueueCollectionNow(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
        let ids = DownloadView.uniqueTrackIds(tracks)
        // already downloaded (e.g. "Retry the tracks not downloaded"): the excluded ones stay out
        let excluded = (collection(kind, id)?.excluded ?? []).filter { ids.contains($0) }
        let wantedTracks = tracks.filter { !excluded.contains($0.id) }
        try await library.addDownloads(wantedTracks, single: false)
        try await library.markCollectionDownloaded(kind, id, tracks)
        addItems(wantedTracks, single: false)
        setCollection(Collection(kind: kind, id: id, trackIds: ids, excluded: excluded))
        emit(.collection(kind: kind, id: id, downloaded: true))
    }

    private func syncCollectionNow(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
        guard let prev = collection(kind, id) else { return }
        let next = DownloadView.uniqueTrackIds(tracks)
        // exclusions of the tracks that stay are kept (markCollectionDownloaded does the same in the database)
        let excluded = prev.excluded.filter { next.contains($0) }
        // only new tracks: a collection's `failed` does not restart at every playlist edit; not the excluded ones
        let added = tracks.filter { items[$0.id] == nil && !excluded.contains($0.id) }
        try await library.addDownloads(added, single: false)
        try await library.markCollectionDownloaded(kind, id, tracks)
        addItems(added, single: false)
        setCollection(Collection(kind: kind, id: id, trackIds: next, excluded: excluded))
        for t in prev.trackIds where !next.contains(t) && !wanted(t) { try await removeTrackNow(t) }
        emit(.collection(kind: kind, id: id, downloaded: true))
    }

    private func removeNow(_ trackId: String) async throws {
        // excluded from the downloaded collections that contain it: not downloaded again by itself
        let affected = collections.filter { $0.counts(trackId) }
        if !affected.isEmpty {
            try await library.setTrackExcluded(trackId, true)
            for c in affected { c.excluded.insert(trackId) }
        }
        try await removeTrackNow(trackId)
        for c in affected {
            // no track left: the collection is no longer downloaded (as removeCollection)
            if c.trackIds.allSatisfy({ c.excluded.contains($0) }) {
                try await removeCollectionNow(c.kind, c.id)
            } else {
                emit(.collection(kind: c.kind, id: c.id, downloaded: true))
            }
        }
    }

    private func retryNow(_ trackId: String) async throws {
        guard items[trackId]?.status == .failed else { return }
        // explicit request: starts at once, even with the queue paused for the network (as wake)
        scheduler = DownloadScheduler.resume(DownloadScheduler.forget(scheduler, trackId))
        try await requeue(trackId)
    }

    private func removeAllNow() async throws {
        for c in collections {
            try await library.unmarkCollection(c.kind, c.id)
            deleteCollection(c.kind, c.id)
            emit(.collection(kind: c.kind, id: c.id, downloaded: false))
        }
        for id in itemOrder { try await removeTrackNow(id) }
        try await reconcileNow()
    }

    private func reloadNow() async throws {
        guard started else { return }
        let rows = try await library.downloads(status: nil)
        let saved = try await library.downloadedCollections()
        // collections first: `wanted` (used removing tracks) must already see the new ones
        let removedCollections = collections
        collections = []
        for c in saved { if let col = toCollection(c) { setCollection(col) } }
        for c in removedCollections where collection(c.kind, c.id) == nil {
            emit(.collection(kind: c.kind, id: c.id, downloaded: false))
        }
        let inDb = Set(rows.map(\.track.id))
        for id in itemOrder where !inDb.contains(id) { try await removeTrackNow(id) }
        for r in rows {
            if let item = items[r.track.id] {
                item.single = r.single
                continue
            }
            setItem(Item(track: r.track, status: r.status, single: r.single, fileName: r.fileName))
            emit(.status(trackId: r.track.id, status: r.status))
        }
        for c in collections { emit(.collection(kind: c.kind, id: c.id, downloaded: true)) }
    }

    private func markMissingNow(_ trackId: String) async throws {
        guard let item = items[trackId], item.status == .done, active[trackId] == nil else { return }
        if !wanted(trackId) {
            try await removeTrackNow(trackId)
            return
        }
        do { try fs.remove(item.fileName ?? DownloadFiles.fileName(for: trackId)) } catch { report(error) }
        scheduler = DownloadScheduler.forget(scheduler, trackId)
        try await requeue(trackId)
    }

    // MARK: API

    /// Start: loads the state, `downloading` → `queued`, deletes leftover parts, reconciles and starts. Idempotent: a
    /// second call returns when the first start has finished loading (the loaded state emits no events).
    public func start() async throws {
        try await serial { try await $0.startNow() }
        pump()
    }

    /// Downloads tracks on their own (track menu "Download"). A track excluded from downloaded collections (R22) goes
    /// back into them instead (the exclusion is removed, it does not become a single download). Returns when they are
    /// queued (not downloaded).
    public func enqueueTracks(_ tracks: [Track]) async throws {
        try await serial { try await $0.enqueueTracksNow(tracks) }
        pump()
    }

    /// Marks the collection downloaded and queues the missing tracks (failed ones too), except the excluded ones if
    /// the collection was already downloaded.
    public func enqueueCollection(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
        try await serial { try await $0.enqueueCollectionNow(kind, id, tracks) }
        pump()
    }

    /// When a collection changes (e.g. playlist edited): if downloaded, new tracks are queued and removed ones deleted
    /// (unless single or of another downloaded collection); exclusions of the remaining tracks are kept. Otherwise
    /// nothing.
    public func syncCollection(_ kind: CollectionKind, _ id: String, _ tracks: [Track]) async throws {
        try await serial { try await $0.syncCollectionNow(kind, id, tracks) }
        pump()
    }

    /// "Remove download" (R22): cancels the running download, deletes file and row (the single download too). If the
    /// track is in downloaded collections it is excluded from them: sync and reconcile do not download it again until
    /// it is downloaded again (enqueueTracks). A collection left without non-excluded tracks is no longer downloaded.
    public func remove(_ trackId: String) async throws {
        try await serial { try await $0.removeNow(trackId) }
        pump()
    }

    /// "Retry download": a failed track goes back to the queue and the queue restarts at once (even if paused for the
    /// network). Other states or unknown tracks: nothing.
    public func retry(_ trackId: String) async throws {
        try await serial { try await $0.retryNow(trackId) }
        pump()
    }

    /// Removes the collection and its tracks' files, except singles or another downloaded collection's.
    public func removeCollection(_ kind: CollectionKind, _ id: String) async throws {
        try await serial { try await $0.removeCollectionNow(kind, id) }
        pump()
    }

    /// Removes every download (Settings › Remove all downloads): downloaded collections and single tracks, queued or
    /// running ones too (cancelled), with files and rows; then reconciles the folder (orphan files).
    public func removeAll() async throws {
        try await serial { try await $0.removeAllNow() }
        pump()
    }

    /// Realigns database and folder (see DownloadFiles.planReconcile).
    public func reconcile() async throws {
        try await serial { try await $0.reconcileNow() }
        pump()
    }

    /// Rereads tracks and downloaded collections from the database (after a restore, which changes them without going
    /// through here), in line with the other operations: collections take the saved list, tracks without a row are
    /// removed (download cancelled, file deleted), new ones are queued; the in-memory state of the others does not
    /// change. Before start it does nothing (start already reads the database).
    public func reload() async throws {
        try await serial { try await $0.reloadNow() }
        pump()
    }

    /// The player did not find (or could not decode) the file of a `done` track. As reconcile for a `done` without a
    /// file: queued again if still wanted (single or in a downloaded collection), otherwise removed; the file, if
    /// present but unreadable, is deleted. Tracks not `done` or unknown: nothing.
    public func markMissing(_ trackId: String) async throws {
        try await serial { try await $0.markMissingNow(trackId) }
        pump()
    }

    /// Retry at once (app in the foreground): removes pauses and waits.
    public func wake() {
        scheduler = DownloadScheduler.resume(scheduler)
        pump()
    }

    /// Listener called synchronously for every event (keep it short; hop to the main actor if needed).
    @discardableResult
    public nonisolated func subscribe(_ listener: @escaping @Sendable (DownloadEvent) -> Void) -> DownloadSubscription {
        let s = DownloadSubscription(id: UUID())
        hub.add(s.id, listener)
        return s
    }

    public nonisolated func unsubscribe(_ s: DownloadSubscription) { hub.remove(s.id) }

    public func status(_ trackId: String) -> DownloadStatus? { items[trackId]?.status }

    /// Downloaded on its own (track menu), not only as part of a downloaded collection.
    public func isSingle(_ trackId: String) -> Bool { items[trackId]?.single ?? false }

    /// The track is in at least one downloaded collection, without being excluded.
    public func inDownloadedCollection(_ trackId: String) -> Bool { collections.contains { $0.counts(trackId) } }

    /// The track is excluded from the downloaded collection (R22).
    public func isExcluded(_ kind: CollectionKind, _ id: String, _ trackId: String) -> Bool {
        collection(kind, id)?.excluded.contains(trackId) ?? false
    }

    /// Progress of a track's running download.
    public func trackProgress(_ trackId: String) -> (bytesWritten: Int, totalBytes: Int)? {
        active[trackId].map { ($0.written, $0.total) }
    }

    /// `done` tracks of a downloaded collection over its non-excluded tracks (0/0 when not downloaded).
    public func progress(_ kind: CollectionKind, _ id: String) -> (done: Int, total: Int) {
        guard let c = collection(kind, id) else { return (0, 0) }
        let counted = c.trackIds.filter { !c.excluded.contains($0) }
        return (counted.filter { items[$0]?.status == .done }.count, counted.count)
    }

    public func isCollectionDownloaded(_ kind: CollectionKind, _ id: String) -> Bool { collection(kind, id) != nil }

    /// Why the queue is stopped: `space` or `network` (repeated network errors), nil when it is not. Stays set during
    /// the automatic retries, until a download succeeds, space is enough or the queue empties.
    public func pauseReason() -> PauseReason? { paused?.reason }

    /// With the space pause: bytes to free for the waiting track.
    public func missingSpaceBytes() -> Int64? { paused?.reason == .space ? paused?.missingBytes : nil }

    /// Returns when no operation nor download is running (waiting timers do not count; fired ones do).
    public func idle() async {
        while true {
            await tail?.value
            let fired = hops.pending
            for t in fired { await t.value }
            let running = active.values.compactMap(\.task)
            if running.isEmpty && fired.isEmpty { return }
            for t in running { await t.value }
        }
    }
}

/// The downloader steps a library restore needs (SF backupService afterRestore).
public protocol RestorableDownloader: Sendable {
    func remove(_ trackId: String) async throws
    func reload() async throws
    func reconcile() async throws
}

extension Downloader: RestorableDownloader {}

/// After a backup replaced the library (SF afterRestore): downloads of tracks no longer in it are removed one by one,
/// then the downloader rereads its state and reconciles the folder (orphan files go). Each step is independent: an
/// error is reported and the next step still runs (the library is already restored).
public func afterMusicRestore(removedDownloads: [String], downloader: some RestorableDownloader,
                              onError: @Sendable (Error) -> Void = { _ in }) async {
    for id in removedDownloads {
        do { try await downloader.remove(id) } catch { onError(error) }
    }
    do { try await downloader.reload() } catch { onError(error) }
    do { try await downloader.reconcile() } catch { onError(error) }
}
