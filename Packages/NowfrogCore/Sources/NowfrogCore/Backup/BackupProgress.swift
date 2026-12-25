import Foundation

public enum BackupPhase: String, Sendable, Equatable {
    /// Reading the Documents folder and asking the server what it has.
    case preparing
    case uploading
    /// Removing from the backup what was deleted on the phone, and recording the result.
    case finishing
}

/// Where a running backup is, for Settings. `section` is a top folder of Documents ("Music", "Journal"), never a
/// file name: those can be private (a voice memo's title, a saved page).
public struct BackupProgress: Sendable, Equatable {
    public var phase: BackupPhase
    public var bytesSent: Int
    public var bytesTotal: Int
    public var filesDone: Int
    public var filesTotal: Int
    public var section: String?
    /// nil until a few seconds of sending tell.
    public var bytesPerSecond: Double?
    public var secondsLeft: Double?

    public init(phase: BackupPhase = .preparing, bytesSent: Int = 0, bytesTotal: Int = 0, filesDone: Int = 0,
                filesTotal: Int = 0, section: String? = nil, bytesPerSecond: Double? = nil, secondsLeft: Double? = nil) {
        self.phase = phase
        self.bytesSent = bytesSent
        self.bytesTotal = bytesTotal
        self.filesDone = filesDone
        self.filesTotal = filesTotal
        self.section = section
        self.bytesPerSecond = bytesPerSecond
        self.secondsLeft = secondsLeft
    }

    /// 0…1 of the bytes to send; 1 when there is nothing to send.
    public var fraction: Double {
        guard phase != .preparing else { return 0 }
        guard bytesTotal > 0 else { return 1 }
        return min(1, max(0, Double(bytesSent) / Double(bytesTotal)))
    }

    /// The top folder of a Documents path: what the backup shows instead of the file's name.
    public static func section(of path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count > 1, let first = parts.first else { return "Other files" }
        return String(first)
    }

    // MARK: Lines for Settings

    /// One line, where the backup's status shows in Settings.
    public var compactLine: String {
        switch phase {
        case .preparing: return "Preparing…"
        case .finishing: return "Finishing…"
        case .uploading: return "Uploading \(filesLine) · \(Int((fraction * 100).rounded(.down)))%"
        }
    }

    public var phaseName: String {
        switch phase {
        case .preparing: return "Preparing"
        case .uploading: return "Uploading"
        case .finishing: return "Finishing"
        }
    }

    public var bytesLine: String { "\(FolderUsage.format(bytesSent)) of \(FolderUsage.format(bytesTotal))" }

    public var filesLine: String { "\(filesDone) of \(filesTotal) file\(filesTotal == 1 ? "" : "s")" }

    /// "1.2 MB/s · about 3 min left", or nil before the speed is known.
    public var speedLine: String? {
        guard let bytesPerSecond else { return nil }
        guard let secondsLeft else { return Self.speed(bytesPerSecond) }
        return Self.speed(bytesPerSecond) + " · " + Self.timeLeft(secondsLeft)
    }

    public static func speed(_ bytesPerSecond: Double) -> String {
        FolderUsage.format(Int(bytesPerSecond.rounded())) + "/s"
    }

    public static func timeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "about \(minutes) min left" }
        return "about \(minutes / 60) h \(minutes % 60) min left"
    }
}

/// Adds up a backup's progress as it goes. Speed is over the last `window` seconds of sending (the recent past says
/// more about the rest than the whole backup does); the time left is what is left to send at that speed.
public struct BackupProgressTracker: Sendable {
    public private(set) var progress = BackupProgress()
    private let window: TimeInterval
    /// (time, bytes sent so far), oldest first; one sample older than the window is kept as the span's start.
    private var samples: [(at: Date, bytes: Int)] = []
    private var sizes: [String: Int] = [:]
    private var current: (path: String, sent: Int)?

    public init(start: Date, window: TimeInterval = 20) {
        self.window = window
        samples = [(start, 0)]
    }

    /// The files the backup is about to send, with their sizes.
    public mutating func begin(files: [(path: String, size: Int)], at date: Date) {
        sizes = Dictionary(files.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
        progress.phase = .uploading
        progress.bytesTotal = files.reduce(0) { $0 + max(0, $1.size) }
        progress.filesTotal = files.count
        progress.bytesSent = 0
        progress.filesDone = 0
        samples = [(date, 0)]
        updateSpeed()
    }

    public mutating func startFile(_ path: String) {
        current = (path, 0)
        progress.section = BackupProgress.section(of: path)
    }

    /// Bytes of the current file now on the server (a part of a big file).
    public mutating func sent(_ bytes: Int, at date: Date) {
        if var c = current {
            c.sent += bytes
            current = c
        }
        add(bytes, at: date)
    }

    /// The current file is on the server: what was not counted yet of its size is.
    public mutating func finishFile(at date: Date) {
        if let c = current {
            let rest = (sizes[c.path] ?? c.sent) - c.sent
            if rest > 0 { add(rest, at: date) }
        }
        current = nil
        progress.filesDone += 1
        updateSpeed()
    }

    /// The current file was not sent: it leaves the total, so the bar still reaches its end.
    public mutating func failFile() {
        if let c = current {
            let rest = (sizes[c.path] ?? c.sent) - c.sent
            progress.bytesTotal = max(progress.bytesSent, progress.bytesTotal - max(0, rest))
        }
        current = nil
        progress.filesDone += 1
        updateSpeed()
    }

    public mutating func finishing() {
        progress.phase = .finishing
        progress.section = nil
        progress.secondsLeft = nil
    }

    private mutating func add(_ bytes: Int, at date: Date) {
        progress.bytesSent = min(progress.bytesTotal, progress.bytesSent + max(0, bytes))
        samples.append((date, progress.bytesSent))
        // keep the newest sample at or before the window's start, and everything after it
        let start = date.addingTimeInterval(-window)
        if let keep = samples.lastIndex(where: { $0.at <= start }), keep > 0 { samples.removeFirst(keep) }
        updateSpeed()
    }

    private mutating func updateSpeed() {
        guard let first = samples.first, let last = samples.last else { return }
        let span = last.at.timeIntervalSince(first.at)
        guard span >= 2 else {
            progress.bytesPerSecond = nil
            progress.secondsLeft = nil
            return
        }
        let speed = Double(last.bytes - first.bytes) / span
        progress.bytesPerSecond = speed
        let left = progress.bytesTotal - progress.bytesSent
        progress.secondsLeft = progress.phase == .uploading && speed > 0 ? Double(left) / speed : nil
    }
}
