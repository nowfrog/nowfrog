import Foundation

/// Clock and cancellable timers of the automatic backup (injected: tests drive them by hand).
public struct AutoBackupTimers: Sendable {
    /// ms since 1970.
    public var now: @Sendable () -> Int64
    /// Runs `fire` after `ms`; returns the function that cancels it.
    public var set: @Sendable (_ ms: Int64, _ fire: @escaping @Sendable () async -> Void) -> @Sendable () -> Void

    public init(now: @escaping @Sendable () -> Int64,
                set: @escaping @Sendable (Int64, @escaping @Sendable () async -> Void) -> @Sendable () -> Void) {
        self.now = now
        self.set = set
    }

    /// The real clock and `Task.sleep`.
    public static let system = AutoBackupTimers(
        now: { Int64(Date().timeIntervalSince1970 * 1000) },
        set: { ms, fire in
            let task = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
                if Task.isCancelled { return }
                await fire()
            }
            return { task.cancel() }
        })
}

/// `runNow` called (or still waiting) during a restore; message in the active language.
public struct AutoBackupSuspendedError: LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

/// When to back up the library (SF `core/backup/auto.ts`), pure timing logic:
/// - after a change, wait until changes stop for 30 s, but never more than 5 min from the first pending change;
/// - at most one backup an hour (successful or not, manual included): an earlier change waits for the hour;
/// - app in background (`flush`): back up now if a change is pending, still within the hourly limit;
/// - never two backups at once; none during a restore (`suspend`);
/// - errors are silent (`onError`): the change stays pending and is retried when the hour is up.
public actor AutoBackup {
    public static let debounceMs: Int64 = 30_000
    public static let maxWaitMs: Int64 = 5 * 60 * 1000
    public static let minIntervalMs: Int64 = 60 * 60 * 1000

    private let backup: @Sendable () async throws -> Void
    private let timers: AutoBackupTimers
    private let onError: @Sendable (Error) -> Void
    private let suspendedMessage: String
    private let debounceMs: Int64
    private let maxWaitMs: Int64
    private let minIntervalMs: Int64

    private var lastRunAt: Int64?
    private var pending = false
    private var pendingSince: Int64 = 0
    private var running: Task<Void, Never>?
    private var suspended = 0
    private var disposed = false
    private var cancelTimer: (@Sendable () -> Void)?
    private var nextToken = 0
    private var released = Set<Int>()

    public init(backup: @escaping @Sendable () async throws -> Void, timers: AutoBackupTimers = .system, lastRunAt: Int64? = nil,
                onError: @escaping @Sendable (Error) -> Void = { _ in }, translator: SFTranslator,
                debounceMs: Int64 = AutoBackup.debounceMs, maxWaitMs: Int64 = AutoBackup.maxWaitMs,
                minIntervalMs: Int64 = AutoBackup.minIntervalMs) {
        self.backup = backup
        self.timers = timers
        self.lastRunAt = lastRunAt
        self.onError = onError
        self.suspendedMessage = translator.t("backup.suspended")
        self.debounceMs = debounceMs
        self.maxWaitMs = maxWaitMs
        self.minIntervalMs = minIntervalMs
    }

    // MARK: timers

    private func clearTimer() {
        cancelTimer?()
        cancelTimer = nil
    }

    private func schedule(at: Int64) {
        clearTimer()
        if disposed { return }
        cancelTimer = timers.set(max(0, at - timers.now())) { [weak self] in await self?.timerFired() }
    }

    private func timerFired() async {
        cancelTimer = nil
        await attempt()
    }

    /// Waits until no backup is running. `execute` clears `running` only when it gets the actor back, and a waiter here
    /// may get it first: awaiting the finished task again returns at once, without suspending, so the loop would spin
    /// forever holding the actor (and `execute` could never clear it). A task that has finished is cleared here.
    private func idle() async {
        while let r = running {
            await r.value
            if running == r { running = nil }
        }
    }

    private func markPending() {
        if !pending { pendingSince = timers.now() }
        pending = true
    }

    /// Next attempt: end of the debounce (at most the maximum wait), never before the hour is up.
    private func scheduleNext() {
        var at = min(timers.now() + debounceMs, pendingSince + maxWaitMs)
        if let last = lastRunAt { at = max(at, last + minIntervalMs) }
        schedule(at: at)
    }

    /// Runs `backup` (one at a time); the caller handles errors.
    private func execute() async throws {
        await idle()
        // suspended (restore) while waiting for the previous backup: do not start
        if suspended > 0 { throw AutoBackupSuspendedError(message: suspendedMessage) }
        clearTimer()
        lastRunAt = timers.now()
        let work = Task { [backup] in try await backup() }
        let settled = Task { _ = await work.result }
        running = settled
        defer { if running == settled { running = nil } }
        try await work.value
    }

    /// After a backup: changes that arrived meanwhile (or an error) are scheduled again.
    private func afterRun() {
        if pending && suspended == 0 { scheduleNext() }
    }

    private func attempt() async {
        if !pending || suspended > 0 || disposed || running != nil { return }
        if let last = lastRunAt, timers.now() - last < minIntervalMs {
            schedule(at: last + minIntervalMs)
            return
        }
        pending = false
        do {
            try await execute()
        } catch {
            markPending()
            if !(error is AutoBackupSuspendedError) { onError(error) }
        }
        afterRun()
    }

    // MARK: API

    /// The library changed.
    public func changed() {
        markPending()
        if suspended > 0 || disposed { return }
        scheduleNext()
    }

    /// App in background: back up now if a change is pending (within the hourly limit). Never throws.
    public func flush() async {
        if !pending || suspended > 0 || disposed { return }
        clearTimer()
        await idle()
        await attempt()
    }

    /// Back up now, ignoring the hourly limit (manual, folder confirmation). Waits for the one running; throws when it
    /// fails or during a restore. Counts for the hourly limit.
    public func runNow() async throws {
        if suspended > 0 { throw AutoBackupSuspendedError(message: suspendedMessage) }
        let hadPending = pending
        pending = false
        do {
            try await execute()
        } catch {
            if hadPending { markPending() }
            afterRun()
            throw error
        }
        afterRun()
    }

    /// Suspends backups (restore): returns once the running one has finished, with the function that resumes them
    /// (idempotent). Changes arriving meanwhile are saved after the resume.
    public func suspend() async -> @Sendable () async -> Void {
        suspended += 1
        clearTimer()
        await idle()
        nextToken += 1
        let token = nextToken
        return { [weak self] in await self?.release(token) }
    }

    private func release(_ token: Int) {
        guard released.insert(token).inserted else { return }
        suspended -= 1
        afterRun()
    }

    /// Stops the timers (no more automatic backups).
    public func dispose() {
        disposed = true
        clearTimer()
    }

    /// Time of the last backup attempt (ms), for tests and the status.
    public var lastAttemptAt: Int64? { lastRunAt }
}
