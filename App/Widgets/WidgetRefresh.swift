import BackgroundTasks
import Foundation
import UIKit
import WidgetKit
import NowfrogCore

/// Asks WidgetKit to reload only the widgets whose file changed (`WidgetReloadPlan`), and not every time: requests
/// arriving close together become one reload, a little later while the app is in the background (where every reload
/// spends the widgets' daily budget). The installed kinds come from WidgetKit itself; if it can't say, everything.
@MainActor
final class WidgetReloader {
    static let shared = WidgetReloader()

    private var files: Set<WidgetReloadPlan.File> = []
    /// Every request so far concerned the player only: "Now playing" and the Lock Screen controls.
    private var musicStateOnly = true
    private var task: Task<Void, Never>?

    private init() {}

    func request(_ changed: Set<WidgetReloadPlan.File>, musicStateOnly: Bool = false) {
        guard !changed.isEmpty else { return }
        files.formUnion(changed)
        self.musicStateOnly = self.musicStateOnly && musicStateOnly
        task?.cancel()
        let background = UIApplication.shared.applicationState == .background
        // the player's state shows at once; the rest waits for the burst to end
        let delay: Duration = self.musicStateOnly ? .milliseconds(500) : (background ? .seconds(15) : .seconds(1))
        task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// Going to the background: reload now (the app may be suspended any moment).
    func flushSoon() {
        guard !files.isEmpty else { return }
        task?.cancel()
        task = Task { [weak self] in await self?.flush() }
    }

    func flush() async {
        task = nil
        let changed = files
        let musicOnly = musicStateOnly
        files = []
        musicStateOnly = true
        guard !changed.isEmpty else { return }
        guard let installed = try? await WidgetCenter.shared.currentConfigurations() else {
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        let kinds = WidgetReloadPlan.kinds(installed: Set(installed.map(\.kind)), changed: changed, musicStateOnly: musicOnly)
        for kind in kinds.sorted() { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }
}

/// The widgets' background refresh: a `BGAppRefreshTask` iOS runs when it sees fit (best effort: a few times a day
/// for an app in use, never for one force-quit), which rebuilds the widgets' files and reloads them, so they move on
/// to a new day and pick up what synced without nowfrog being opened. Asked for again on every run and every time
/// the app goes to the background.
@MainActor
enum WidgetRefresh {
    /// Also in Info.plist (`BGTaskSchedulerPermittedIdentifiers`, project.yml).
    static let taskID = "com.nowfrog.app.widgets.refresh"
    static let interval: TimeInterval = 3 * 3600
    static let lastRunKey = "widgets.refresh.lastRun"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date().addingTimeInterval(interval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            WidgetPublisher.log("background refresh not scheduled: \((error as NSError).domain) \((error as NSError).code)")
        }
    }

    static func run(_ env: AppEnvironment) async {
        schedule()
        // before the first unlock the sections can't read their files: nothing true to write
        guard UIApplication.shared.isProtectedDataAvailable else {
            WidgetPublisher.log("background refresh skipped: phone not unlocked since restart")
            return
        }
        await env.start()
        WidgetPublisher.shared.start(env)
        // the sections read their files and mirrors at start: give them a moment
        try? await Task.sleep(for: .seconds(6))
        await WidgetPublisher.shared.refreshNow()
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastRunKey)
        // the YouTube watch history from the newest Google Takeout export (at most once a day; resumes if cut short)
        await env.timeSpent.importTakeoutIfDue()
    }

    static var lastRun: Date? {
        let t = UserDefaults.standard.double(forKey: lastRunKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }
}
