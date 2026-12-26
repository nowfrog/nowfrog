import Foundation

/// One long task's progress, for any section: the stage it is in, how far it is when that can be measured, and how
/// it ended. The App draws it with `TaskProgressView` (a real bar when `fraction` is known, an indeterminate one
/// otherwise, then the result line or the error).
public struct TaskProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case running
        case finished
        case failed
    }

    /// "Sending changes", "Downloading the inventory"; for a finished or failed task, the result or the error.
    public var stage: String
    public var done: Int?
    public var total: Int?
    public var phase: Phase

    public init(stage: String, done: Int? = nil, total: Int? = nil, phase: Phase = .running) {
        self.stage = stage
        self.done = done
        self.total = total
        self.phase = phase
    }

    public static func running(_ stage: String, done: Int? = nil, total: Int? = nil) -> TaskProgress {
        TaskProgress(stage: stage, done: done, total: total)
    }

    public static func finished(_ result: String) -> TaskProgress { TaskProgress(stage: result, phase: .finished) }

    public static func failed(_ message: String) -> TaskProgress { TaskProgress(stage: message, phase: .failed) }

    public var isRunning: Bool { phase == .running }

    /// 0…1 while running and measurable; nil means "show an indeterminate bar".
    public var fraction: Double? {
        guard phase == .running, let done, let total, total > 0 else { return nil }
        return min(1, max(0, Double(done) / Double(total)))
    }

    /// What the bar says: "Sending changes… 3/7", "Downloading the inventory…", or the result / the error as is.
    public var line: String {
        guard phase == .running else { return stage }
        if let done, let total, total > 0 { return "\(stage)… \(min(done, total))/\(total)" }
        return "\(stage)…"
    }
}

/// Receives a task's progress; called from whatever task does the work.
public typealias ProgressHandler = @Sendable (TaskProgress) async -> Void
