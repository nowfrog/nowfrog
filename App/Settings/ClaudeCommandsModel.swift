import Foundation
import NowfrogCore

/// Claude's changes to the phone-only sections: pulls the Worker's command inbox (at launch and whenever the app
/// becomes active), applies it through the stores the screens use and acknowledges every command.
@MainActor
final class ClaudeCommandsModel {
    let applier: ClaudeCommandApplier
    /// The nowfrog Worker, or nil when not logged in. Set by `AppEnvironment`.
    var api: @MainActor () async -> APIClient? = { nil }
    /// Runs after a pull that applied at least one command (notifications, RSS counts, backup).
    var afterApply: @MainActor (ClaudeCommandPullReport) async -> Void = { _ in }
    private var pulling = false

    init(stateDirectory: URL, stores: ClaudeCommandStores) {
        applier = ClaudeCommandApplier(ledgerDirectory: stateDirectory, stores: stores, calendar: .autoupdatingCurrent)
    }

    /// One pull at a time; an older Worker without the inbox (404) or no network is ignored until the next time.
    func pull() async {
        guard !pulling, let api = await api() else { return }
        pulling = true
        defer { pulling = false }
        let applier = self.applier
        guard let report = try? await applier.pullReport(api: api, timeZone: TimeZone.current), report.applied > 0 else { return }
        await afterApply(report)
    }

    /// The latest results the Worker keeps, newest first (Settings › Claude).
    func recentResults() async -> [ClaudeCommandRecord] {
        guard let api = await api() else { return [] }
        return (try? await ClaudeCommandApplier.recentResults(api: api)) ?? []
    }
}
