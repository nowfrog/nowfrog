import Foundation

/// Applies Claude's queued commands through the section stores and acknowledges them to the Worker.
///
/// - Commands apply in order, oldest first.
/// - Before a handler runs, an "in progress" entry for its id is written to the ledger and replaced by the result
///   after. A command that made the app quit (or be killed) mid-way is found in progress at the next launch and is
///   reported as failed, never run again: a photo that crashes the decoder cannot crash the app at every launch.
/// - A persisted ledger (`claude-commands.json` in the app's state folder, newest `ledgerLimit` ids) remembers each
///   command's result: a known id is never applied again, its stored result is acknowledged again.
/// - A type whose section is `journal` or `diary` (any case) is rejected before anything else; an unknown type is
///   rejected; a missing target, a locked note or bad arguments fail the command with a short reason (never retried).
public actor ClaudeCommandApplier {
    public static let ledgerName = "claude-commands"
    /// Sections no command may ever touch.
    public static let forbiddenSections: Set<String> = ["journal", "diary"]

    private struct LedgerEntry: Codable {
        var id: String
        var status: ClaudeCommandStatus
        var message: String?
        var at: Date
        /// Written just before the handler ran; still true when the app stopped before it returned.
        var inProgress: Bool?
    }

    /// The result of a command the app stopped in the middle of (found "in progress" at the next launch).
    public static let interruptedMessage = "nowfrog stopped while applying this change (it may be partly applied); it was not tried again"

    private struct LedgerFile: Codable {
        var entries: [LedgerEntry]
    }

    private let ledgerStore: JSONFileStore
    private let ledgerLimit: Int
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private var handlers: [String: ClaudeCommandHandler]
    private var entries: [LedgerEntry] = []
    private var known: [String: ClaudeCommandResult] = [:]
    private var ledgerLoaded = false
    private var busy = false

    public init(ledgerDirectory: URL, stores: ClaudeCommandStores, calendar: Calendar = .current,
                now: @escaping @Sendable () -> Date = { Date() }, ledgerLimit: Int = 2000) {
        ledgerStore = JSONFileStore(directory: ledgerDirectory)
        self.ledgerLimit = max(1, ledgerLimit)
        self.calendar = calendar
        self.now = now
        handlers = ClaudeCommandHandlers.all(stores)
    }

    /// Adds or replaces the handler of a type (tests; a Journal or Diary handler is never called).
    public func register(_ type: String, _ handler: @escaping ClaudeCommandHandler) {
        handlers[type] = handler
    }

    /// The command types this applier can apply, sorted.
    public func supportedTypes() -> [String] {
        handlers.keys.sorted()
    }

    /// The result stored for a command id, if it was handled before.
    public func storedResult(_ id: String) -> ClaudeCommandResult? {
        loadLedger()
        return known[id]
    }

    public static func isForbidden(_ type: String) -> Bool {
        let section = type.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return forbiddenSections.contains(section.trimmingCharacters(in: .whitespaces).lowercased())
    }

    // MARK: Applying

    /// Applies the commands in order. Local days and times are read in `timeZone` (default: the applier's calendar);
    /// staged files (photos Claude sent) come from `files`. While a batch or a pull is running, another call returns
    /// an empty report.
    public func apply(_ commands: [ClaudeCommand], timeZone: TimeZone? = nil,
                      files: (any ClaudeCommandFiles)? = nil) async -> ClaudeCommandPullReport {
        guard !busy else { return ClaudeCommandPullReport() }
        busy = true
        defer { busy = false }
        return await applyAll(commands, timeZone: timeZone, files: files)
    }

    private func applyAll(_ commands: [ClaudeCommand], timeZone: TimeZone?,
                          files: (any ClaudeCommandFiles)?) async -> ClaudeCommandPullReport {
        loadLedger()
        var cal = calendar
        if let timeZone { cal.timeZone = timeZone }
        var report = ClaudeCommandPullReport()
        for c in commands {
            if let stored = known[c.id] {
                report.results.append(stored)
                continue
            }
            markInProgress(c.id)
            let r = await run(c, calendar: cal, files: files)
            record(r)
            report.results.append(r)
            if r.status == .applied {
                report.applied += 1
                report.sections.insert(c.section)
            }
        }
        return report
    }

    private func run(_ c: ClaudeCommand, calendar: Calendar, files: (any ClaudeCommandFiles)?) async -> ClaudeCommandResult {
        if Self.isForbidden(c.type) {
            return ClaudeCommandResult(id: c.id, status: .rejected, message: "Journal and Diary are never changed by Claude")
        }
        guard let handler = handlers[c.type] else {
            return ClaudeCommandResult(id: c.id, status: .rejected, message: "unknown command type")
        }
        do {
            let note = try await handler(c.args, ClaudeCommandContext(calendar: calendar, now: now(), files: files))
            return ClaudeCommandResult(id: c.id, status: .applied, message: note.map { String($0.prefix(300)) })
        } catch {
            return ClaudeCommandResult(id: c.id, status: .failed, message: String(Self.reason(error).prefix(300)))
        }
    }

    static func reason(_ error: Error) -> String {
        if let e = error as? ClaudeCommandError, case .failed(let why) = e { return why }
        if let e = error as? DecodingError { return "Bad arguments: " + ClaudeCommandArgs.describe(e) }
        if let e = error as? LifeStoreError {
            switch e {
            case .notFound: return "not found"
            case .invalid(let why): return why
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    // MARK: Worker

    /// `GET commands/inbox` → apply (staged files downloaded from the same Worker) → `POST commands/ack` with
    /// `{results, timeZone}` (always posted, also with nothing to apply, so the Worker learns the phone's zone). Returns how many commands were applied now.
    @discardableResult
    public func pull(api: APIClient, timeZone: TimeZone) async throws -> Int {
        try await pullReport(api: api, timeZone: timeZone).applied
    }

    public func pullReport(api: APIClient, timeZone: TimeZone) async throws -> ClaudeCommandPullReport {
        struct Ack: Encodable {
            let results: [ClaudeCommandResult]
            let timeZone: String
        }
        struct Answer: Decodable {
            let recorded: Int?
            let left: Int?
        }
        guard !busy else { return ClaudeCommandPullReport() }
        busy = true
        defer { busy = false }
        let inbox: ClaudeCommandInbox = try await api.get("commands/inbox")
        let report = await applyAll(inbox.commands, timeZone: timeZone, files: WorkerCommandFiles(api: api))
        let _: Answer = try await api.send("POST", "commands/ack", body: Ack(results: report.results, timeZone: timeZone.identifier))
        return report
    }

    /// The latest results the Worker keeps (`GET commands/results`), newest first.
    public static func recentResults(api: APIClient) async throws -> [ClaudeCommandRecord] {
        struct Answer: Decodable { let results: [ClaudeCommandRecord] }
        let answer: Answer = try await api.get("commands/results")
        return answer.results
    }

    // MARK: Ledger

    private func loadLedger() {
        guard !ledgerLoaded else { return }
        ledgerLoaded = true
        // An unreadable ledger is moved aside by JSONFileStore; starting empty only risks re-applying what the
        // Worker still holds, which its own inbox would have dropped after the ack.
        let file = (try? ledgerStore.read(LedgerFile.self, name: Self.ledgerName)) ?? nil
        entries = Array((file?.entries ?? []).suffix(ledgerLimit))
        known = [:]
        for e in entries {
            known[e.id] = e.inProgress == true
                ? ClaudeCommandResult(id: e.id, status: .failed, message: Self.interruptedMessage)
                : ClaudeCommandResult(id: e.id, status: e.status, message: e.message)
        }
    }

    /// Kept on disk before the handler runs; `record` replaces it with the result.
    private func markInProgress(_ id: String) {
        entries.append(LedgerEntry(id: id, status: .failed, message: Self.interruptedMessage, at: now(), inProgress: true))
        trimAndWrite()
    }

    /// Kept before the next command runs, so a crash mid-batch never applies one twice.
    private func record(_ r: ClaudeCommandResult) {
        let entry = LedgerEntry(id: r.id, status: r.status, message: r.message, at: now())
        if let i = entries.lastIndex(where: { $0.id == r.id && $0.inProgress == true }) {
            entries[i] = entry
        } else {
            entries.append(entry)
        }
        known[r.id] = r
        trimAndWrite()
    }

    private func trimAndWrite() {
        if entries.count > ledgerLimit {
            let dropped = entries.prefix(entries.count - ledgerLimit)
            entries.removeFirst(dropped.count)
            let still = Set(entries.map(\.id))
            for e in dropped where !still.contains(e.id) { known[e.id] = nil }
        }
        try? ledgerStore.write(LedgerFile(entries: entries), name: Self.ledgerName)
    }
}
