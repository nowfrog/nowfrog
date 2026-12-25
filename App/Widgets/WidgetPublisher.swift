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

    private init() {}

    func start(_ env: AppEnvironment) {
        guard self.env == nil else { return }
        self.env = env
        listenForCheckOffs()
        watchMusic()
        WidgetMusicShelfSource.shared.start(env)
        Task {
            await applyCompletions()
            // the sections read their files and mirrors at start; give them a moment before the first snapshot
            try? await Task.sleep(for: .seconds(2))
            publish()
        }
    }

    func becameActive() {
        if let env { WidgetMusicShelfSource.shared.refreshSoon(env) }
        Task {
            await applyCompletions()
            publish()
        }
    }

    /// Going to the background: write now, not after the debounce (the app may be suspended any moment).
    func enteredBackground() {
        debounce?.cancel()
        publish()
    }

    // MARK: Snapshot

    private func scheduleChange() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.publish()
        }
    }

    /// Builds the snapshot from Today's content while observing everything it read, so the next change to any of it
    /// publishes again.
    func publish() {
        guard let env, let dir = WidgetContainer.directory() else { return }
        // the player is read outside the observation: it changes often, and only a new track or play/pause matters
        // (`watchMusic`)
        let playing = WidgetSidecarSource.nowPlaying(env)
        let (built, side) = withObservationTracking {
            (Self.build(env), WidgetSidecarSource.build(env, nowPlaying: playing))
        } onChange: {
            Task { @MainActor in WidgetPublisher.shared.scheduleChange() }
        }
        let snapshot = built.snapshot
        var comparable = snapshot
        comparable.generatedAt = lastWritten?.generatedAt ?? snapshot.generatedAt
        let changed = comparable != lastWritten
        // Midnight passed: a new day must be written even if nothing else changed (the widget's "stale" check).
        let newDay = lastWritten.map { !Calendar.autoupdatingCurrent.isDate($0.generatedAt, inSameDayAs: snapshot.generatedAt) } ?? true
        var reloadAll = false
        if changed || newDay {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if let url = WidgetContainer.snapshotURL() {
                    try snapshot.encoded().write(to: url, options: .atomic)
                }
                lastWritten = snapshot
                reloadAll = true
            } catch {
                return
            }
        }
        let sidecarChange = writeSidecar(side.sidecar)
        switch sidecarChange {
        case .all: reloadAll = true
        case .music where !reloadAll:
            for kind in WidgetContainer.musicKinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
        default: break
        }
        if reloadAll { WidgetCenter.shared.reloadAllTimelines() }
        // Control Center's Play/Pause shows the state too
        if sidecarChange != .none { ControlCenter.shared.reloadControls(ofKind: WidgetContainer.playPauseControlKind) }
        let keep = snapshot.imageNames.union(side.sidecar.imageNames)
        let musicOnly = Set([side.sidecar.nowPlaying?.image].compactMap { $0 }).subtracting(snapshot.imageNames)
        writeImages(built.images + side.images, keep: keep, musicOnly: musicOnly)
    }

    private enum SidecarChange { case none, music, all }

    /// The sidecar next to the snapshot. Only the music changed: only "Now playing" reloads (a track change while
    /// the app plays in the background must not spend every widget's reload budget).
    private func writeSidecar(_ sidecar: WidgetSidecar) -> SidecarChange {
        guard let url = WidgetContainer.sidecarURL() else { return .none }
        var comparable = sidecar
        comparable.generatedAt = lastSidecar?.generatedAt ?? sidecar.generatedAt
        let newDayCheck = lastSidecar.map { !Calendar.autoupdatingCurrent.isDate($0.generatedAt, inSameDayAs: sidecar.generatedAt) } ?? true
        guard comparable != lastSidecar || newDayCheck else { return .none }
        let newDay = newDayCheck
        var withoutMusic = comparable
        withoutMusic.nowPlaying = lastSidecar?.nowPlaying
        let onlyMusic = lastSidecar != nil && withoutMusic == lastSidecar && !newDay
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sidecar.encoded().write(to: url, options: .atomic)
            lastSidecar = sidecar
        } catch {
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

    /// Makes the missing JPEGs with each section's own image cache (offline copies first), removes the unused ones,
    /// and reloads the widgets when a picture was added.
    private func writeImages(_ jobs: [WidgetImageJob], keep: Set<String>, musicOnly: Set<String> = []) {
        guard let dir = WidgetContainer.imagesDirectory(), let env else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let existing = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in WidgetImages.stale(existing: existing, keep: keep) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        let missing = jobs.filter { !existing.contains($0.name) }
        guard !missing.isEmpty, imageTask == nil else { return }
        imageTask = Task { [weak self] in
            var added: [String] = []
            for job in missing {
                guard let image = await Self.image(job.source, env: env) else { continue }
                let side = job.backdrop ? WidgetImages.backdropPixels : WidgetImages.coverPixels
                let target = dir.appendingPathComponent(job.name)
                let ok = await Task.detached(priority: .utility) {
                    guard let data = WidgetPublisher.jpeg(image, maxPixel: CGFloat(side)) else { return false }
                    return (try? data.write(to: target, options: .atomic)) != nil
                }.value
                if ok { added.append(job.name) }
            }
            if !added.isEmpty {
                // a new track's artwork only concerns "Now playing"
                if Set(added).isSubset(of: musicOnly) {
                    WidgetCenter.shared.reloadTimelines(ofKind: WidgetContainer.nowPlayingKind)
                } else {
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
            self?.imageTask = nil
        }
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
            if applied { publish() }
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
        publish()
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
