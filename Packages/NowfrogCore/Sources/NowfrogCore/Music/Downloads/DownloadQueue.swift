import Foundation

/// Splitting a download in Range requests (SF `core/downloads/parts.ts`): googlevideo is fast up to ~11 MiB per
/// request, so no request is over 8 MiB.
public enum DownloadParts {
    public static let maxPartBytes = 8 * 1024 * 1024

    /// Contiguous inclusive ranges covering `contentLength` bytes; empty for an invalid length or part size.
    public static func split(contentLength: Int, maxBytes: Int = maxPartBytes) -> [ClosedRange<Int>] {
        guard maxBytes > 0, contentLength > 0 else { return [] }
        return stride(from: 0, to: contentLength, by: maxBytes).map { $0...(min($0 + maxBytes, contentLength) - 1) }
    }
}

public enum DownloadStatus: String, Codable, Sendable, CaseIterable {
    case queued, downloading, done, failed
    /// After a restart a `downloading` row was interrupted (tasks do not survive).
    public var restored: DownloadStatus { self == .downloading ? .queued : self }
}

/// `interrupted`: the network (offline, lost connection, timeout), retried without using attempts; `error`: the rest.
public enum FailureKind: String, Sendable { case interrupted, error }
public enum PauseReason: String, Sendable { case network, space }

/// An already classified downloader error (wrong size = error, paused task = interrupted).
public struct DownloadError: Error, Equatable, Sendable, LocalizedError {
    public let kind: FailureKind
    public let message: String
    public init(kind: FailureKind, message: String) { self.kind = kind; self.message = message }
    public var errorDescription: String? { message }
}

/// Errors that know whether they are a network interruption (e.g. a YouTube stream error with reason network/timeout).
public protocol DownloadFailureClassifying: Error {
    var downloadFailureKind: FailureKind { get }
}

public struct RetryState: Equatable, Sendable {
    /// `error` failures of the track.
    public var errors: Int
    /// The track does not restart before this instant (ms).
    public var notBefore: Int64
}

public struct SchedulerState: Equatable, Sendable {
    public var retries: [String: RetryState] = [:]
    /// Network errors in a row (any track); a success resets it.
    public var networkStreak = 0
    public var pause: (reason: PauseReason, until: Int64)? {
        get { pauseReason.map { ($0, pauseUntil) } }
        set { pauseReason = newValue?.reason; pauseUntil = newValue?.until ?? 0 }
    }
    private var pauseReason: PauseReason?
    private var pauseUntil: Int64 = 0
    public init() {}
}

/// Download queue (SF `core/downloads/queue.ts`): which tracks to start, attempts, pauses. Pure functions over an
/// immutable state the app's downloader keeps.
public enum DownloadScheduler {
    public static let maxParallel = 2
    public static let maxAttempts = 2
    public static let spaceMarginBytes: Int64 = 200 * 1000 * 1000
    public static let retryBaseMs: Int64 = 5_000
    public static let maxRetryDelayMs: Int64 = 5 * 60_000
    public static let networkErrorsBeforePause = 3
    public static let pauseRetryMs: Int64 = 30_000
    /// AAC itag 140 (~130 kbit/s peak): bytes per second to estimate the size before knowing it.
    public static let bytesPerSecEstimate = 16_500.0
    public static let unknownSizeEstimate: Int64 = 10 * 1024 * 1024

    /// Wait after the n-th failure (n ≥ 1): 5 s, 10 s, 20 s… at most 5 min.
    public static func retryDelayMs(_ n: Int) -> Int64 {
        let exp = max(0, n - 1)
        if exp >= 20 { return maxRetryDelayMs }
        return min(retryBaseMs * (Int64(1) << Int64(exp)), maxRetryDelayMs)
    }

    public static func estimateBytes(_ durationSec: Double) -> Int64 {
        durationSec > 0 ? Int64((durationSec * bytesPerSecEstimate).rounded(.up)) : unknownSizeEstimate
    }

    /// True if at least `spaceMarginBytes` stay free after the download; unknown free space → true.
    public static func hasRoom(available: Double?, needed: Int64) -> Bool {
        guard let available, available.isFinite else { return true }
        return available - Double(needed) >= Double(spaceMarginBytes)
    }

    public static func missingBytes(available: Double?, needed: Int64) -> Int64 {
        if hasRoom(available: available, needed: needed) { return 0 }
        return Int64((Double(needed) + Double(spaceMarginBytes) - (available ?? 0)).rounded())
    }

    public static func isPaused(_ s: SchedulerState, now: Int64) -> Bool {
        guard let p = s.pause else { return false }
        return now < p.until
    }

    private static func ready(_ s: SchedulerState, _ id: String, _ now: Int64) -> Bool {
        guard let r = s.retries[id] else { return true }
        return r.notBefore <= now
    }

    /// Queued tracks to start now (in order), not waiting, up to `maxParallel` active; none while paused.
    public static func selectToStart(_ s: SchedulerState, _ queued: [String], active: Int, now: Int64) -> [String] {
        if isPaused(s, now: now) { return [] }
        let slots = maxParallel - active
        guard slots > 0 else { return [] }
        return Array(queued.filter { ready(s, $0, now) }.prefix(slots))
    }

    public static func recordSuccess(_ s: SchedulerState, _ id: String) -> SchedulerState {
        var out = s
        out.retries[id] = nil
        out.networkStreak = 0
        return out
    }

    public static func recordFailure(_ s: SchedulerState, _ id: String, _ kind: FailureKind, now: Int64)
        -> (state: SchedulerState, status: DownloadStatus) {
        var out = s
        let prev = s.retries[id] ?? RetryState(errors: 0, notBefore: 0)
        if kind == .error {
            let errors = prev.errors + 1
            if errors >= maxAttempts {
                out.retries[id] = nil
                return (out, .failed)
            }
            out.retries[id] = RetryState(errors: errors, notBefore: now + retryDelayMs(errors))
            return (out, .queued)
        }
        let streak = s.networkStreak + 1
        // offline, retry at least every pauseRetryMs, even after a long interruption
        let delay = min(retryDelayMs(streak), pauseRetryMs)
        out.retries[id] = RetryState(errors: prev.errors, notBefore: now + delay)
        out.networkStreak = streak
        if streak >= networkErrorsBeforePause { out.pause = (.network, now + pauseRetryMs) }
        return (out, .queued)
    }

    public static func pauseForSpace(_ s: SchedulerState, now: Int64) -> SchedulerState {
        var out = s
        out.pause = (.space, now + pauseRetryMs)
        return out
    }

    /// Retry at once (app in the foreground, space freed): no pause, no waits; counted attempts stay.
    public static func resume(_ s: SchedulerState) -> SchedulerState {
        var out = s
        out.retries = s.retries.mapValues { RetryState(errors: $0.errors, notBefore: 0) }
        out.pause = nil
        return out
    }

    public static func forget(_ s: SchedulerState, _ id: String) -> SchedulerState {
        var out = s
        out.retries[id] = nil
        return out
    }

    /// When to look at the queue again (end of the pause or of the first wait), or nil.
    public static func nextWakeAt(_ s: SchedulerState, _ queued: [String], now: Int64) -> Int64? {
        guard !queued.isEmpty else { return nil }
        if isPaused(s, now: now), let p = s.pause { return p.until }
        var next: Int64?
        for id in queued {
            if let r = s.retries[id], r.notBefore > now, next == nil || r.notBefore < next! { next = r.notBefore }
        }
        return next
    }

    // SF NETWORK_MESSAGE, TASK_ERROR, TASK_NOT_NETWORK
    private static let networkMessage = try! NSRegularExpression(
        pattern: "fetch failed|network request failed|failed to fetch|load failed|network error|internet connection|network connection|timed out|could not connect|hostname could not be found|offline|not connected",
        options: [.caseInsensitive])
    private static let taskError = "Unable to download a file:"
    private static let taskNotNetwork = try! NSRegularExpression(
        pattern: "server returned HTTP \\d{3}|Failed to move downloaded file|completed without a saved file")

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Classification of an error message (SF `failureKind` on Error.message).
    public static func failureKind(message: String) -> FailureKind {
        if matches(taskNotNetwork, message) { return .error }
        if message.contains(taskError) { return .interrupted }
        return matches(networkMessage, message) ? .interrupted : .error
    }

    private static let networkCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
        .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .cancelled, .secureConnectionFailed,
    ]

    /// A failed download → interrupted (network) or error.
    /// Reason of a YouTube StreamUnavailableError (SF queue.ts): network and timeout are interruptions (retried
    /// without using an attempt, they count towards the network pause); blocked, unplayable and the rest are errors.
    public static func failureKind(streamReason: String) -> FailureKind {
        streamReason == "network" || streamReason == "timeout" ? .interrupted : .error
    }

    public static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? DownloadError { return e.kind }
        if let e = error as? DownloadFailureClassifying { return e.downloadFailureKind }
        if let e = error as? URLError { return networkCodes.contains(e.code) ? .interrupted : .error }
        if error is RangeDownloadError { return .error }
        if error is CancellationError { return .interrupted }
        return failureKind(message: (error as NSError).localizedDescription)
    }
}
