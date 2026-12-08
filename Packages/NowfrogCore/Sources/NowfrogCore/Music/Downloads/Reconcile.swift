import Foundation

public struct ReconcileRow: Equatable, Sendable {
    public var trackId: String
    public var status: DownloadStatus
    /// Present for `done` rows.
    public var fileName: String?
    /// Downloaded on its own or part of a downloaded collection.
    public var wanted: Bool
    public init(trackId: String, status: DownloadStatus, fileName: String? = nil, wanted: Bool) {
        self.trackId = trackId; self.status = status; self.fileName = fileName; self.wanted = wanted
    }
}

public struct ReconcilePlan: Equatable, Sendable {
    public var requeue: [String] = []
    public var removeRows: [String] = []
    public var deleteFiles: [String] = []
}

/// File names of downloads and database ↔ folder reconcile (SF `core/downloads/reconcile.ts`). Only the file name
/// (`<videoId>.m4a`) is stored, never a path; parts are `<name>.partN` while downloading.
public enum DownloadFiles {
    private static let partSuffix = try! NSRegularExpression(pattern: "\\.part\\d*$")

    public static func fileName(for trackId: String) -> String {
        String(trackId.unicodeScalars.map { s -> Character in
            let ok = (s >= "A" && s <= "Z") || (s >= "a" && s <= "z") || (s >= "0" && s <= "9") || s == "_" || s == "-"
            return ok ? Character(s) : "_"
        }) + ".m4a"
    }

    public static func partFileName(_ fileName: String, _ index: Int) -> String { "\(fileName).part\(index)" }

    public static func isPartFile(_ name: String) -> Bool {
        partSuffix.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    private static func stripPart(_ name: String) -> String {
        partSuffix.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: "")
    }

    /// Rows vs files: parts deleted and `downloading` requeued; a `done` without its file requeued (still wanted);
    /// unwanted rows removed with their file; orphan `.m4a` deleted. Active downloads untouched; unknown files kept.
    public static func planReconcile(rows: [ReconcileRow], files: [String], active: Set<String> = []) -> ReconcilePlan {
        let activeFiles = Set(active.map(fileName(for:)))
        let present = Set(files)
        var keep = Set<String>()
        var plan = ReconcilePlan()
        for r in rows where !active.contains(r.trackId) {
            if !r.wanted { plan.removeRows.append(r.trackId); continue }
            if r.status == .downloading {
                plan.requeue.append(r.trackId)
            } else if r.status == .done {
                let name = r.fileName ?? fileName(for: r.trackId)
                if present.contains(name) { keep.insert(name) } else { plan.requeue.append(r.trackId) }
            }
        }
        plan.deleteFiles = files.filter { name in
            if isPartFile(name) { return !activeFiles.contains(stripPart(name)) }
            if name.hasSuffix(".m4a") { return !keep.contains(name) && !activeFiles.contains(name) }
            return false
        }
        return plan
    }
}

/// Runs `task` at most once at a time (SF `coalesce`): close requests become one run after `delayMs`; a request
/// during a run schedules another at its end.
public actor Coalesced {
    public typealias SetTimer = @Sendable (_ fire: @escaping @Sendable () -> Void, _ ms: Int) -> Void
    private let delayMs: Int
    private let setTimer: SetTimer
    private let onError: (@Sendable (Error) -> Void)?
    private let task: @Sendable () async throws -> Void
    private var scheduled = false
    private var running = false
    private var again = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    public init(delayMs: Int, setTimer: SetTimer? = nil, onError: (@Sendable (Error) -> Void)? = nil,
                task: @escaping @Sendable () async throws -> Void) {
        self.delayMs = delayMs
        self.setTimer = setTimer ?? { fire, ms in
            Task { try? await Task.sleep(for: .milliseconds(ms)); fire() }
        }
        self.onError = onError
        self.task = task
    }

    public func request() {
        if running { again = true; return }
        if scheduled { return }
        scheduled = true
        setTimer({ [weak self] in Task { await self?.fire() } }, delayMs)
    }

    private func fire() async {
        scheduled = false
        running = true
        for w in startWaiters { w.resume() }
        startWaiters = []
        do { try await task() } catch { onError?(error) }
        running = false
        if again { again = false; request() }
        for w in waiters { w.resume() }
        waiters = []
    }

    /// Waits until no run is in progress and none is about to start from a fired timer (tests).
    public func idle() async {
        if !running && !scheduled { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Waits until a run has started (tests).
    public func started() async {
        if running { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
}
