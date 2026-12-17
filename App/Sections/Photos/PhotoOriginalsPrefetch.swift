import Foundation
import Network
import NowfrogCore
import UIKit

/// Downloads originals from Google Drive to this iPhone's disk cache ahead of time, so opening a photo is instant:
/// only on Wi-Fi (or another unmetered, unconstrained network), not in Low Power Mode, two at a time at low priority.
/// Order and limits are `OriginalsPrefetchQueue`'s: what the grid shows first, then the library newest first; never
/// past the cap (nothing cached is evicted for it), and never below 2 GB free on the phone. Videos are not prefetched.
/// While the person waits for an original (the viewer), running downloads are cancelled and retried later. Nothing
/// runs while nowfrog is in the background (Music keeps the app running there: the downloads are not the music's).
@MainActor @Observable
final class PhotoOriginalsPrefetch {
    enum Status: Equatable {
        case notConnected
        case waitingForWiFi
        case lowPower
        case paused
        case downloading(left: Int)
        case full
        case done
        case starting
    }

    private(set) var status: Status = .starting

    @ObservationIgnored weak var originals: PhotoOriginals?
    @ObservationIgnored private var queue = OriginalsPrefetchQueue(capBytes: 1_000_000_000)
    @ObservationIgnored private var photos: [String: PhotoEntry] = [:]
    @ObservationIgnored private var library: [PhotoEntry] = []
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var networkOK = false
    @ObservationIgnored private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @ObservationIgnored private var paused = 0
    @ObservationIgnored private var libraryLoaded = false
    @ObservationIgnored private var indexed = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var backoffUntil: Date?
    @ObservationIgnored private var failuresInARow = 0
    @ObservationIgnored private var sinceSpaceCheck = 0
    @ObservationIgnored private var inBackground = false

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            Task { @MainActor in self?.networkChanged(ok) }
        }
        monitor.start(queue: DispatchQueue(label: "nowfrog.photos.prefetch.path", qos: .utility))
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            let low = ProcessInfo.processInfo.isLowPowerModeEnabled
            Task { @MainActor in
                self?.lowPower = low
                self?.pump()
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setBackground(true) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setBackground(false) }
        }
    }

    /// In the background the running downloads stop (retried later) and none starts until nowfrog is back in front.
    private func setBackground(_ on: Bool) {
        guard on != inBackground else { return }
        inBackground = on
        if on { pause(except: nil) } else { resume() }
    }

    // MARK: Inputs

    /// The manifest's photos (after each refresh): the order, and which originals are on the phone already (the cache
    /// folder is listed once, off the main thread).
    func setLibrary(_ list: [PhotoEntry]) {
        library = list
        reload()
    }

    private func reload() {
        guard let originals else { return }
        let list = library, cache = originals.cache, cap = originals.capBytes
        loading?.cancel()
        loading = Task { [weak self] in
            let (order, cached, used, free) = await Task.detached(priority: .utility) {
                let order = OriginalsPrefetchQueue.recentFirst(list)
                let names = cache.cachedNames()
                let cached = Set(order.filter { names.contains(LRUDiskCache.name(for: $0)) })
                return (order, cached, cache.totalBytes(), Self.freeSpace())
            }.value
            guard let self, !Task.isCancelled else { return }
            for t in self.tasks.values { t.cancel() }
            self.tasks = [:]
            var q = OriginalsPrefetchQueue(capBytes: cap == LRUDiskCache.unlimited ? nil : cap, estimate: self.queue.estimate)
            q.setLibrary(order, cached: cached)
            q.usedBytes = used
            q.freeBytes = free
            self.queue = q
            self.photos = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            self.libraryLoaded = true
            self.pump()
        }
    }

    /// The Drive id map is filled (or could not be): downloads may start without a lookup per photo.
    func indexReady() {
        indexed = true
        pump()
    }

    /// The photos a grid shows now come first.
    func focus(_ entries: [PhotoEntry]) {
        guard libraryLoaded else { return }
        queue.focus(on: entries.filter { !$0.isVideo }.map(\.id))
        pump()
    }

    /// The person waits for an original: stop the background downloads (except that photo's) until `resume`.
    func pause(except id: String?) {
        paused += 1
        for (key, task) in tasks where key != id { task.cancel() }
        refreshStatus()
    }

    func resume() {
        paused = max(0, paused - 1)
        pump()
    }

    /// The cap changed in Settings: recount what is cached and go on (or stop).
    func capChanged() {
        guard libraryLoaded else { return }
        reload()
    }

    /// Originals cleared: everything is to download again.
    func cacheCleared() {
        reload()
    }

    /// Drive disconnected.
    func stop() {
        for t in tasks.values { t.cancel() }
        tasks = [:]
        indexed = false
        refreshStatus()
    }

    private func networkChanged(_ ok: Bool) {
        networkOK = ok
        if !ok {
            for t in tasks.values { t.cancel() }
        } else {
            backoffUntil = nil
        }
        pump()
    }

    // MARK: Running

    private var mayRun: Bool {
        guard let originals, originals.connected, libraryLoaded, indexed, networkOK, !lowPower, paused == 0,
              originals.userWaits == 0 else { return false }
        if let until = backoffUntil, until > Date() { return false }
        return true
    }

    private func pump() {
        defer { refreshStatus() }
        guard mayRun, let originals else { return }
        while let id = queue.next() {
            guard let entry = photos[id], !entry.isVideo else {
                queue.finished(id, bytes: nil)
                continue
            }
            tasks[id] = Task(priority: .utility) { [weak self] in
                var outcome: Outcome
                do {
                    let url = try await originals.fetch(entry, background: true)
                    outcome = url.map { .stored(Self.size($0)) } ?? .refused
                } catch GoogleDriveError.notFound {
                    outcome = .gone
                } catch {
                    outcome = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                        ? .cancelled : .failed
                }
                self?.done(id, outcome)
            }
        }
    }

    private enum Outcome {
        case stored(Int)
        case refused
        case gone
        case cancelled
        case failed
    }

    private func done(_ id: String, _ outcome: Outcome) {
        tasks[id] = nil
        switch outcome {
        case .stored(let bytes):
            queue.finished(id, bytes: bytes)
            failuresInARow = 0
            sinceSpaceCheck += 1
            if sinceSpaceCheck >= 25 {
                sinceSpaceCheck = 0
                Task { [weak self] in
                    let free = await Task.detached(priority: .utility) { Self.freeSpace() }.value
                    self?.queue.freeBytes = free
                }
            }
        case .refused:
            // It did not fit under the cap after all: stop until the cap or the cache changes.
            queue.finished(id, bytes: nil)
            queue.usedBytes = max(queue.usedBytes, queue.capBytes ?? queue.usedBytes)
        case .gone:
            queue.finished(id, bytes: nil)
        case .cancelled:
            queue.cancelled(id)
        case .failed:
            // Offline, Drive busy (rate limit), a server error: try again later, waiting longer each time.
            queue.cancelled(id)
            failuresInARow += 1
            let wait = min(600, 15 * (1 << min(failuresInARow, 6)))
            backoffUntil = Date().addingTimeInterval(TimeInterval(wait))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait + 1))
                self?.pump()
            }
        }
        pump()
    }

    private func refreshStatus() {
        let s: Status
        if originals?.connected != true {
            s = .notConnected
        } else if !libraryLoaded || !indexed {
            s = .starting
        } else if !networkOK {
            s = .waitingForWiFi
        } else if lowPower {
            s = .lowPower
        } else if paused > 0 || (originals?.userWaits ?? 0) > 0 || (backoffUntil.map { $0 > Date() } ?? false) {
            s = .paused
        } else if queue.remaining + queue.running.count == 0 {
            s = .done
        } else if queue.running.isEmpty && queue.isFull {
            s = .full
        } else {
            s = .downloading(left: queue.remaining + queue.running.count)
        }
        if s != status { status = s }
    }

    nonisolated private static func size(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Free space for "important" data (what iOS would free for the app), `Int.max` when unknown.
    nonisolated static func freeSpace() -> Int {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = v.volumeAvailableCapacityForImportantUsage else { return .max }
        return Int(clamping: free)
    }
}
