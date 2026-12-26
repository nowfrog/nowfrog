import Observation
import SwiftUI
import UIKit
import WidgetKit
import NowfrogCore

/// Keeps the Home and Lock Screen widgets in step with Today: whenever what Today shows changes (observed, then
/// debounced) and when the app goes to the background, it writes `WidgetSnapshot` and the small cover JPEGs into the
/// App Group and asks WidgetKit to reload. It also applies the reminders checked off in a widget
/// (`WidgetCompletionQueue`): at launch, on every return to the foreground and at once when the widget pings the
/// running app (Darwin notification).
@MainActor
final class WidgetPublisher {
    static let shared = WidgetPublisher()

    private weak var env: AppEnvironment?
    private var debounce: Task<Void, Never>?
    private var imageTask: Task<Void, Never>?
    private var applying = false
    /// The last snapshot written, without its time: an unchanged Today writes nothing and reloads nothing.
    private var lastWritten: WidgetSnapshot?
    /// The last sidecar written (`WidgetSidecar`), compared the same way.
    private var lastSidecar: WidgetSidecar?
    /// When publishing started.
    private var startedAt = Date()
    /// When the sections the widgets' covers come from (Games, Movies) had read their files, nil until then. Before
    /// it, the app was launched in the background (a music widget's button, Control Center) and never started its
    /// sections: what they hold is nothing, not the truth, so only the music state is written (`publishMusic`).
    private var readyAt: Date?
    /// The latest build waiting for its pictures to be on disk before it is written (`commit`).
    private var pending: Pending?
    private var pictureTask: Task<Void, Never>?
    /// Pictures that could not be made lately (offline, a removed cover): not tried again for a while, so a track
    /// change never waits on them.
    private var failedPictures: [String: Date] = [:]
    /// When each picture was last named by a written file (`WidgetPictureLedger`, `Widgets/pictures.json`).
    private var ledger: WidgetPictureLedger?
    /// The files' protection was checked (once per launch, `secureFiles`).
    private var secured = false
    /// Every section has had `loadGrace` to read its files: what the app builds is the truth from now on, in the
    /// foreground or not (`loadedSections`).
    private var settled = false
    /// When "publish skipped: phone locked" was last logged.
    private var lockedLoggedAt: Date?
    /// Music-only writes since the last one logged, and when that was.
    private var musicWrites = 0
    private var musicLoggedAt: Date?

    /// An empty file is not written over one with content this soon after the sections loaded, and cover lists that
    /// came out empty keep the file's (`WidgetCarryOver`).
    static let loadGrace: TimeInterval = 45
    /// How long a build waits for its pictures before it is written anyway (the pictures follow with a reload).
    static let pictureWait: Duration = .seconds(20)
    static let retryFailedPicture: TimeInterval = 10 * 60

    private struct Pending {
        let id = UUID()
        var snapshot: WidgetSnapshot?
        var sidecar: WidgetSidecar
        var jobs: [WidgetImageJob]
        /// Only Now Playing's state: the music kinds reload, nothing else is written or pruned.
        var musicOnly: Bool
        var reason: String
        var carried: [String]
    }

    private init() {}

    func start(_ env: AppEnvironment) {
        guard self.env == nil else { return }
        self.env = env
        startedAt = Date()
        listenForCheckOffs()
        listenForTimeChanges()
        watchMusic()
        WidgetMusicShelfSource.shared.start(env)
        Task {
            await applyCompletions()
            // the sections read their files and mirrors at start; give them a moment before the first snapshot
            try? await Task.sleep(for: .seconds(2))
            publish("launch")
        }
    }

    func becameActive() {
        if let env { WidgetMusicShelfSource.shared.refreshSoon(env) }
        Task {
            await applyCompletions()
            publish("foreground")
        }
    }

    /// Going to the background: write now, not after the debounce (the app may be suspended any moment), and plan
    /// the next background refresh.
    func enteredBackground() {
        debounce?.cancel()
        publish("background")
        WidgetReloader.shared.flushSoon()
        WidgetRefresh.schedule()
    }

    /// Midnight, a new time zone, a clock change: today is another day for every widget.
    func timeChanged() {
        publish("day or clock changed")
        WidgetReloader.shared.request([.snapshot, .sidecar])
    }

    /// The background refresh (`WidgetRefresh`): write and reload everything, even if nothing changed in memory
    /// (the day moved on; the widgets' timelines may have run out).
    func refreshNow() async {
        // the sections were just started (a background refresh): let Games and Movies read their files first
        if let env {
            for _ in 0..<30 where !(env.games.loaded && env.movies.loaded) {
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        publish("refresh")
        // the files go out with their pictures (or after `pictureWait`), never before
        await pictureTask?.value
        WidgetReloader.shared.request([.snapshot, .sidecar])
        await WidgetReloader.shared.flush()
    }

    private func listenForTimeChanges() {
        for name in [UIApplication.significantTimeChangeNotification, Notification.Name.NSCalendarDayChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { WidgetPublisher.shared.timeChanged() }
            }
        }
    }

    /// One line in the widgets' diagnostics log (Settings › Diagnostics › Widgets).
    static func log(_ message: String) {
        guard let url = WidgetContainer.diagnosticsURL() else { return }
        WidgetDiagnostics.append(message, source: "app", to: url)
    }

    // MARK: Snapshot

    private func scheduleChange() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.publish("change")
        }
    }

    /// Builds the snapshot from Today's content while observing everything it read, so the next change to any of it
    /// publishes again. The files are written once their pictures are on disk (`commit`).
    func publish(_ reason: String = "update") {
        guard let env, WidgetContainer.directory() != nil else { return }
        // Before the first unlock after a restart (a background launch) the sections can't read their files: what
        // they hold then is not the truth, and the widgets keep what they have.
        guard UIApplication.shared.isProtectedDataAvailable else {
            if lockedLoggedAt.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
                lockedLoggedAt = Date()
                Self.log("publish skipped (\(reason)): protected data unavailable")
            }
            return
        }
        secureFiles()
        // the player is read outside the observation: it changes often, and only a new track or play/pause matters
        // (`watchMusic`)
        let playing = WidgetSidecarSource.nowPlaying(env)
        if let live = WidgetSidecarSource.lastPlayed(env) { WidgetMusicShelfSource.shared.remember(live) }
        // the sections the covers come from have read their files (observed: when they have, this publishes again)
        let ready = withObservationTracking {
            env.games.loaded && env.movies.loaded
        } onChange: {
            Task { @MainActor in WidgetPublisher.shared.scheduleChange() }
        }
        guard ready else {
            publishMusic(reason, playing: playing)
            return
        }
        if readyAt == nil {
            readyAt = Date()
            Self.log("sections loaded \(Int(Date().timeIntervalSince(startedAt))) s after the publisher started")
            // once every section has had its moment, write what they hold as the truth (a deletion shows)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.loadGrace + 1))
                self?.publish("sections settled")
            }
        }
        let (built, side) = withObservationTracking {
            (Self.build(env), WidgetSidecarSource.build(env, nowPlaying: playing))
        } onChange: {
            Task { @MainActor in WidgetPublisher.shared.scheduleChange() }
        }
        var snapshot = built.snapshot
        var sidecar = side.sidecar
        var carried: [String] = []
        // a cover list that came out empty while its own section is still loading keeps the file's; once the section
        // has loaded (or a publish with everything loaded was written), an empty list is the truth
        let loaded = loadedSections(env)
        if loaded != Set(WidgetCoverSection.allCases) {
            let s = WidgetCarryOver.snapshot(snapshot, previous: lastWritten ?? WidgetContainer.readSnapshot(), loaded: loaded)
            let c = WidgetCarryOver.sidecar(sidecar, previous: lastSidecar ?? WidgetContainer.readSidecar(), loaded: loaded)
            snapshot = s.value
            sidecar = c.value
            carried = s.kept + c.kept.map { "sidecar." + $0 }
        }
        var seen = Set<String>()
        let jobs = (built.images + side.images).filter { seen.insert($0.name).inserted }
        enqueue(Pending(snapshot: snapshot, sidecar: sidecar, jobs: jobs, musicOnly: false, reason: reason, carried: carried))
    }

    /// The cover sections that have read their files in this process. Music has no such flag: it counts once a
    /// publish was made `loadGrace` after Games and Movies loaded, and from then on every section does.
    private func loadedSections(_ env: AppEnvironment) -> Set<WidgetCoverSection> {
        if settled { return Set(WidgetCoverSection.allCases) }
        if let readyAt, Date().timeIntervalSince(readyAt) >= Self.loadGrace {
            settled = true
            return Set(WidgetCoverSection.allCases)
        }
        var out = Set<WidgetCoverSection>()
        if env.games.loaded { out.insert(.games) }
        if env.movies.loaded { out.insert(.movies) }
        if env.tvShows.loaded { out.insert(.tv) }
        if env.books.loaded { out.insert(.books) }
        return out
    }

    /// The app runs without its sections (launched in the background by a music button): only Now Playing's state goes
    /// into the sidecar the widgets already have. Nothing else is rebuilt, written or pruned, no other widget reloads.
    private func publishMusic(_ reason: String, playing: WidgetSidecarBuilder.Input.NowPlaying?) {
        guard let env, var base = lastSidecar ?? WidgetContainer.readSidecar() else {
            Self.log("publish (\(reason)): sections not loaded and no sidecar yet, nothing written")
            return
        }
        let side = WidgetSidecarSource.build(env, nowPlaying: playing)
        base.nowPlaying = side.sidecar.nowPlaying
        if let last = side.sidecar.lastPlayed { base.lastPlayed = last }
        if let shelf = side.sidecar.musicShelf { base.musicShelf = shelf }
        let names = base.imageNames
        let jobs = side.images.filter { names.contains($0.name) }
        enqueue(Pending(snapshot: nil, sidecar: base, jobs: jobs, musicOnly: true, reason: reason + ", sections not loaded",
                        carried: []))
    }

    /// The newest build replaces any waiting one; it is written now if its pictures are all on disk, else once they
    /// are made (or after `pictureWait`).
    private func enqueue(_ p: Pending) {
        pending = p
        let missing = missingPictures(p.jobs)
        if missing.isEmpty {
            commit()
            return
        }
        // written after `pictureWait` at the latest, pictures or not
        let id = p.id
        Task { [weak self] in
            try? await Task.sleep(for: Self.pictureWait)
            guard let self, self.pending?.id == id else { return }
            Self.log("pictures still being made after \(Self.pictureWait): writing without them")
            self.commit()
        }
        makePictures()
    }

    private func missingPictures(_ jobs: [WidgetImageJob]) -> [WidgetImageJob] {
        guard let dir = WidgetContainer.imagesDirectory() else { return [] }
        let now = Date()
        return jobs.filter { job in
            if let failed = failedPictures[job.name], now.timeIntervalSince(failed) < Self.retryFailedPicture { return false }
            return !FileManager.default.fileExists(atPath: dir.appendingPathComponent(job.name).path)
        }
    }

    /// Writes the waiting build: the snapshot and the sidecar (each only when changed), the reloads of the widgets
    /// that read a written file, then the pictures' ledger and, at most once a day, the pruning.
    private func commit() {
        guard let p = pending, let dir = WidgetContainer.directory() else { return }
        pending = nil
        var snapshotState = "unchanged"
        var snapshotWritten = false
        var heldBack = false
        if let snapshot = p.snapshot {
            var comparable = snapshot
            comparable.generatedAt = lastWritten?.generatedAt ?? snapshot.generatedAt
            let changed = comparable != lastWritten
            // Midnight passed: a new day must be written even if nothing else changed (the widget's "stale" check).
            let newDay = lastWritten.map { !Calendar.autoupdatingCurrent.isDate($0.generatedAt, inSameDayAs: snapshot.generatedAt) } ?? true
            if changed || newDay {
                if holdBack(empty: !snapshot.hasContent, existing: { WidgetContainer.readSnapshot()?.hasContent == true }) {
                    snapshotState = "held back (empty over content)"
                    heldBack = true
                    scheduleChange()
                } else {
                    do {
                        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        if let url = WidgetContainer.snapshotURL() {
                            // atomic: written to a temporary file and renamed, so a widget reading meanwhile gets the
                            // old file or the new one, never half of one
                            try snapshot.encoded().write(to: url, options: WidgetFileProtection.data)
                        }
                        lastWritten = snapshot
                        snapshotWritten = true
                        snapshotState = "written"
                    } catch {
                        Self.log("snapshot not written: \((error as NSError).domain) \((error as NSError).code)")
                        return
                    }
                }
            }
        }
        let sidecarChange = writeSidecar(p.sidecar, musicOnly: p.musicOnly)
        if sidecarChange == .heldBack { heldBack = true }
        var files = Set<WidgetReloadPlan.File>()
        if snapshotWritten { files.insert(.snapshot) }
        switch sidecarChange {
        case .all: files.insert(.sidecar)
        case .music: WidgetReloader.shared.request([.sidecar], musicStateOnly: !snapshotWritten)
        case .none, .heldBack: break
        }
        if !files.isEmpty { WidgetReloader.shared.request(files) }
        // Control Center's Play/Pause shows the state too
        if sidecarChange == .music || sidecarChange == .all {
            ControlCenter.shared.reloadControls(ofKind: WidgetContainer.playPauseControlKind)
        }
        let named = (lastWritten?.imageNames ?? []).union((lastSidecar ?? p.sidecar).imageNames)
        let onDisk = pictureNames()
        let present = named.intersection(onDisk).count
        if snapshotWritten || sidecarChange != .none || heldBack {
            // a track change writes the music state every few minutes: one line per 10 minutes for those, every other
            // publish its own line
            let musicOnly = !snapshotWritten && !heldBack && sidecarChange == .music
            musicWrites += musicOnly ? 1 : 0
            if !musicOnly || musicLoggedAt.map({ Date().timeIntervalSince($0) >= 600 }) ?? true {
                if musicOnly { musicLoggedAt = Date() }
                let carried = p.carried.isEmpty ? "" : ", kept from the file: " + p.carried.joined(separator: " ")
                let music = musicOnly && musicWrites > 1 ? " (\(musicWrites) music writes)" : ""
                Self.log("publish (\(p.reason)\(UIApplication.shared.applicationState == .background ? ", background" : "")): "
                         + "snapshot \(snapshotState), sidecar \(sidecarChange.rawValue)\(music), "
                         + "pictures \(present)/\(named.count) on disk" + carried)
                if musicOnly { musicWrites = 0 }
            }
        }
        // the pictures every file written so far names stay; a file kept back still uses its pictures
        guard !heldBack else { return }
        updateLedger(named: named, onDisk: onDisk, allowPrune: !p.musicOnly)
    }

    /// An empty file over one with content, before the sections have settled: they are still reading their files.
    private func holdBack(empty: Bool, existing: () -> Bool) -> Bool {
        guard empty, !settled else { return false }
        return existing()
    }

    private enum SidecarChange: String { case none = "unchanged", music = "music only", all = "written", heldBack = "held back" }

    /// The sidecar next to the snapshot. Only the music changed: only "Now playing" reloads (a track change while
    /// the app plays in the background must not spend every widget's reload budget).
    private func writeSidecar(_ sidecar: WidgetSidecar, musicOnly: Bool) -> SidecarChange {
        guard let url = WidgetContainer.sidecarURL() else { return .none }
        var comparable = sidecar
        comparable.generatedAt = lastSidecar?.generatedAt ?? sidecar.generatedAt
        let newDayCheck = lastSidecar.map { !Calendar.autoupdatingCurrent.isDate($0.generatedAt, inSameDayAs: sidecar.generatedAt) } ?? true
        guard comparable != lastSidecar || (newDayCheck && !musicOnly) else { return .none }
        let newDay = newDayCheck
        var withoutMusic = comparable
        withoutMusic.nowPlaying = lastSidecar?.nowPlaying
        withoutMusic.lastPlayed = lastSidecar?.lastPlayed
        let onlyMusic = musicOnly || (lastSidecar != nil && withoutMusic == lastSidecar && !newDay)
        if !musicOnly, holdBack(empty: !sidecar.hasContent, existing: { WidgetContainer.readSidecar()?.hasContent == true }) {
            scheduleChange()
            return .heldBack
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sidecar.encoded().write(to: url, options: WidgetFileProtection.data)
            lastSidecar = sidecar
        } catch {
            Self.log("sidecar not written: \((error as NSError).domain) \((error as NSError).code)")
            return .none
        }
        return onlyMusic ? .music : .all
    }

    // MARK: Music

    /// The track and play/pause as last seen: the player's state changes far more often than that.
    private var musicKey: String?

    /// Observes the player; only a new track or a play/pause schedules a publish.
    private func watchMusic() {
        guard let env else { return }
        musicKey = withObservationTracking {
            WidgetSidecarSource.musicKey(env)
        } onChange: {
            Task { @MainActor in WidgetPublisher.shared.musicMaybeChanged() }
        }
    }

    private func musicMaybeChanged() {
        let before = musicKey
        watchMusic()
        if musicKey != before {
            scheduleChange()
            // a new track is a new play: Jump back in and the listening stats move
            if let env { WidgetMusicShelfSource.shared.refreshSoon(env, delay: .seconds(5)) }
        }
    }

    private static func build(_ env: AppEnvironment) -> (snapshot: WidgetSnapshot, images: [WidgetImageJob]) {
        let now = Date()
        let cal = Calendar.autoupdatingCurrent
        let content = TodayContent(env: env, model: env.today, now: now)
        let range = TodayAgenda.range(now: now, calendar: cal)
        let colors = Dictionary(env.calendar.calendars.map { ($0.id, $0.colorHex) }, uniquingKeysWith: { a, _ in a })
        let input = WidgetSnapshotBuilder.Input(
            now: now,
            occurrences: env.calendar.occurrences(from: range.from, to: range.to),
            calendarColors: colors,
            reminders: env.reminders.reminders,
            renewals: content.renewals,
            tv: content.tv,
            upcoming: env.tvShows.upcoming,
            moviePick: content.moviePick,
            moviePickList: content.watchlistSlug,
            books: content.books,
            games: content.games,
            music: content.music,
            weeklyIsFresh: content.freshWeekly != nil,
            rssUnread: content.rssUnread,
            social: content.social,
            counters: content.counters,
            rssTop: content.rssTop.map { .init(id: $0.article.id, title: $0.article.title, feed: $0.feedTitle) },
            socialDrafts: env.today.socialDrafts,
            shop: content.shop,
            presence: content.presence,
            lastMemo: content.lastMemo,
            memoCount: content.memoCount,
            notes: content.notes,
            activity: content.activity,
            hiddenCards: env.today.preferences.hidden)
        return WidgetSnapshotBuilder.build(input, calendar: cal)
    }

    // MARK: Images

    /// Makes the waiting build's missing JPEGs with each section's own image cache (offline copies first), one task at
    /// a time; a newer build arriving meanwhile has its own made in the same run. Then writes the build. A picture
    /// added after its file was written (`pictureWait` passed) reloads the widgets of that file. Never rewrites a
    /// file: a name is only made when it is missing.
    private func makePictures() {
        guard pictureTask == nil, let env, let dir = WidgetContainer.imagesDirectory() else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // finishing in the background is allowed for a little while: the files must not go out without pictures
        endPictureBackgroundTask()
        pictureBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "widget pictures") {
            // out of background time: what is waiting goes out now, the rest follows on the next run
            MainActor.assumeIsolated {
                WidgetPublisher.shared.commit()
                WidgetPublisher.shared.endPictureBackgroundTask()
            }
        }
        // the publisher lives as long as the app: held strongly, so the background task always ends
        pictureTask = Task {
            var added: [String] = []
            var failed = 0
            var rounds = 0
            while let p = self.pending, rounds < 4 {
                rounds += 1
                let todo = self.missingPictures(p.jobs)
                if todo.isEmpty { break }
                for job in todo {
                    let target = dir.appendingPathComponent(job.name)
                    if FileManager.default.fileExists(atPath: target.path) { continue }
                    guard let image = await Self.image(job.source, env: env) else {
                        self.failedPictures[job.name] = Date()
                        failed += 1
                        continue
                    }
                    let side = job.backdrop ? WidgetImages.backdropPixels : WidgetImages.coverPixels
                    let ok = await Task.detached(priority: .utility) {
                        guard let data = WidgetPublisher.jpeg(image, maxPixel: CGFloat(side)) else { return false }
                        return (try? data.write(to: target, options: WidgetFileProtection.pictures)) != nil
                    }.value
                    if ok { added.append(job.name) } else { self.failedPictures[job.name] = Date(); failed += 1 }
                }
            }
            if !added.isEmpty || failed > 0 {
                Self.log("pictures: \(added.count) made, \(failed) could not be made")
            }
            let wasWaiting = self.pending != nil
            self.commit()
            // pictures that came after their file was written: reload the widgets of that file
            if !wasWaiting, !added.isEmpty {
                let snapshotImages = self.lastWritten?.imageNames ?? []
                let music = Set([self.lastSidecar?.nowPlaying?.image, self.lastSidecar?.lastPlayed?.image].compactMap { $0 })
                if Set(added).isSubset(of: music.subtracting(snapshotImages)) {
                    WidgetReloader.shared.request([.sidecar], musicStateOnly: true)
                } else {
                    var files = Set<WidgetReloadPlan.File>()
                    if !Set(added).isDisjoint(with: snapshotImages) { files.insert(.snapshot) }
                    if !Set(added).subtracting(snapshotImages).isEmpty { files.insert(.sidecar) }
                    WidgetReloader.shared.request(files)
                }
            }
            self.pictureTask = nil
            self.endPictureBackgroundTask()
        }
    }

    private var pictureBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    private func endPictureBackgroundTask() {
        guard pictureBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(pictureBackgroundTask)
        pictureBackgroundTask = .invalid
    }

    private func pictureNames() -> Set<String> {
        guard let dir = WidgetContainer.imagesDirectory() else { return [] }
        return Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".jpg") })
    }

    /// Notes that the written files name these pictures now, and at most once a day (in the foreground, never on a
    /// music-only write) removes the pictures no written file has named for `WidgetPictureLedger.grace`: a widget
    /// drawing any entry of its week-long timeline, a timeline WidgetKit did not reload, or its own older copy of a
    /// file still finds its pictures.
    private func updateLedger(named: Set<String>, onDisk: Set<String>, allowPrune: Bool) {
        guard let dir = WidgetContainer.directory(), let images = WidgetContainer.imagesDirectory() else { return }
        let url = dir.appendingPathComponent(WidgetPictureLedger.fileName)
        let now = Date()
        var ledger = self.ledger ?? (try? Data(contentsOf: url)).flatMap(WidgetPictureLedger.decode) ?? WidgetPictureLedger()
        let before = ledger
        ledger.adopt(existing: Array(onDisk), at: now)
        // an hour's precision is enough against an 8-day grace, and spares a write per track change
        let known = ledger.lastUsed
        ledger.touch(Set(named.filter { (known[$0] ?? .distantPast) < now.addingTimeInterval(-3600) }), at: now)
        if allowPrune, ledger.shouldPrune(now: now), UIApplication.shared.applicationState == .active {
            let gone = ledger.prunable(existing: Array(onDisk), referenced: named, now: now)
            for name in gone { try? FileManager.default.removeItem(at: images.appendingPathComponent(name)) }
            let remaining = pictureNames()
            ledger.pruned(remaining: Array(remaining), at: now)
            let days = Int(WidgetPictureLedger.grace / 86_400)
            Self.log("pictures pruned: \(gone.count) unused for \(days) days, \(remaining.count) kept")
        }
        self.ledger = ledger
        guard ledger != before else { return }
        try? ledger.encoded().write(to: url, options: WidgetFileProtection.data)
    }

    /// Once per launch: a file the widgets read that an older build (or the container's default) left "complete"
    /// (unreadable 10 seconds after the phone locks), unprotected or with no class is moved to "until the first
    /// unlock", the class every widget file is written with now. The classes found go to the log.
    private func secureFiles() {
        guard !secured, let dir = WidgetContainer.directory(), let images = WidgetContainer.imagesDirectory() else { return }
        secured = true
        let fm = FileManager.default
        try? fm.createDirectory(at: images, withIntermediateDirectories: true)
        var found: [String: Int] = [:]
        var fixed = 0
        func secure(_ url: URL) {
            let current = (try? fm.attributesOfItem(atPath: url.path))?[.protectionKey] as? FileProtectionType
            found[current?.rawValue.replacingOccurrences(of: "NSFileProtection", with: "") ?? "unknown", default: 0] += 1
            // no class (nil), `FileProtectionType.none`, complete or complete unless open: all become "until the first
            // unlock"; only a file already in that class is left as it is
            guard WidgetFileProtection.needsUpgrade(current?.rawValue) else { return }
            let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            if (try? fm.setAttributes(attributes, ofItemAtPath: url.path)) != nil { fixed += 1 }
        }
        secure(dir)
        secure(images)
        for sub in [WidgetCompletionQueue.folder, WidgetCounterTapQueue.folder] {
            let folder = dir.appendingPathComponent(sub, isDirectory: true)
            guard fm.fileExists(atPath: folder.path) else { continue }
            secure(folder)
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] { secure(folder.appendingPathComponent(name)) }
        }
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".json") || name.hasSuffix(".log") {
            secure(dir.appendingPathComponent(name))
        }
        for name in (try? fm.contentsOfDirectory(atPath: images.path)) ?? [] where name.hasSuffix(".jpg") {
            secure(images.appendingPathComponent(name))
        }
        let summary = found.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        Self.log("file protection: \(summary); \(fixed) changed")
    }

    private static func image(_ source: WidgetImageSource, env: AppEnvironment) async -> UIImage? {
        switch source {
        case .url(let s):
            guard let url = TVImageMemory.https(s) else { return nil }
            return await TVImageMemory.shared.load(url)
        case .moviePoster(let path):
            guard let url = MovieImages.poster(path, size: .w342) else { return nil }
            return await MoviesImageCache.shared.image(url, maxPixel: CGFloat(WidgetImages.coverPixels))
        case .movieBackdrop(let path):
            guard let url = MovieImages.poster(path, size: .w780) else { return nil }
            return await MoviesImageCache.shared.image(url, maxPixel: CGFloat(WidgetImages.backdropPixels))
        case .book(let id):
            guard let book = env.books.library.books.first(where: { $0.id == id }),
                  let source = await env.books.coverSource(book) else { return nil }
            return await env.books.covers.image(for: source, maxPixel: CGFloat(WidgetImages.coverPixels))
        case .game(let id):
            guard let game = env.games.games.first(where: { $0.id == id }) else { return nil }
            for s in GameCover.sources(game) {
                let source: GameImageLoader.Source
                switch s {
                case .remote(let u): source = .remote(u)
                case .asset(let n): source = .asset(.covers, n)
                }
                if let img = await env.games.images.image(source, px: WidgetImages.coverPixels) { return img }
            }
            return nil
        }
    }

    /// Downscaled (never upscaled), opaque, 1× JPEG: widgets get a few MB of memory.
    nonisolated private static func jpeg(_ image: UIImage, maxPixel: CGFloat) -> Data? {
        // Core Graphics only: safe off the main thread.
        guard let cg = image.cgImage else { return image.jpegData(compressionQuality: 0.8) }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let factor = min(1, maxPixel / max(w, h))
        let width = max(1, Int((w * factor).rounded())), height = max(1, Int((h * factor).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(rect)
        ctx.draw(cg, in: rect)
        guard let out = ctx.makeImage() else { return nil }
        return UIImage(cgImage: out).jpegData(compressionQuality: 0.8)
    }

    // MARK: Reminder check-offs

    /// Applies every queued check-off to the Reminders files (the ReminderStore publishes to the section's model,
    /// so Today and the snapshot follow). A reminder deleted meanwhile is dropped; one that failed to save stays
    /// queued for next time.
    func applyCompletions() async {
        guard !applying, let queue = WidgetContainer.completions() else { return }
        applying = true
        defer { applying = false }
        queue.removeUnreadable()
        let pending = queue.pending()
        let applied = await applyCounterTaps()
        guard !pending.isEmpty else {
            if applied { publish("counter taps") }
            return
        }
        let store = LifeStores.shared.reminders
        for item in pending {
            do {
                _ = try await store.setCompleted(item.completion.id, true)
                queue.remove(item.url)
            } catch LifeStoreError.notFound {
                queue.remove(item.url)
            } catch {
                continue
            }
        }
        publish("check-offs")
    }

    /// The +1 taps made in a widget, added through the CounterStore (as a tap in Counters would) at the time they were
    /// made. A counter deleted meanwhile drops its taps; one that failed to save stays queued. True when any was added.
    private func applyCounterTaps() async -> Bool {
        guard let queue = WidgetContainer.counterTaps() else { return false }
        queue.removeUnreadable()
        let pending = queue.pending()
        guard !pending.isEmpty else { return false }
        let store = LifeStores.shared.counters
        var added = false
        for item in pending {
            do {
                _ = try await store.add(item.tap.delta, to: item.tap.counter, at: item.tap.at)
                queue.remove(item.url)
                added = true
            } catch LifeStoreError.notFound {
                queue.remove(item.url)
            } catch {
                continue
            }
        }
        return added
    }

    private func listenForCheckOffs() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, nil, { _, _, _, _, _ in
            Task { @MainActor in await WidgetPublisher.shared.applyCompletions() }
        }, WidgetCompletionQueue.darwinNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, nil, { _, _, _, _, _ in
            Task { @MainActor in await WidgetPublisher.shared.applyCompletions() }
        }, WidgetCounterTapQueue.darwinNotification as CFString, nil, .deliverImmediately)
    }
}
