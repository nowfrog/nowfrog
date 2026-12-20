import AVFoundation
import SwiftUI
import UIKit
import NowfrogCore

/// The players of the Shorts feed: current + previous one + next two are loaded (the web's lookahead), every other
/// download is dropped. The video on screen is watched (`tick`): one that was told to play and does not move (a
/// broken connection, a pause from iOS, a failed load) is started or loaded again, where it was.
@MainActor @Observable
final class SmileShortsPlayers {
    private(set) var players: [String: AVPlayer] = [:]
    private(set) var ready: Set<String> = []
    private(set) var failed: Set<String> = []
    /// The video on screen is waiting for more of the download.
    private(set) var buffering = false
    /// Each video's displayed size, once known (decides fill or fit).
    private(set) var sizes: [String: CGSize] = [:]
    var muted = true {
        didSet { for p in players.values { p.isMuted = muted } }
    }
    @ObservationIgnored var onEnded: (@MainActor (String) -> Void)?
    /// What should be playing now. A player made later (a slow token, a retry) starts by itself when it is this one.
    @ObservationIgnored private var focused: String?
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var wanted: Set<String> = []
    @ObservationIgnored private var attaching: Set<String> = []
    @ObservationIgnored private var attempts: [String: Int] = [:]
    /// Where a video loaded again goes on from.
    @ObservationIgnored private var resumeAt: [String: CMTime] = [:]
    @ObservationIgnored private var lastTime: Double = -1
    @ObservationIgnored private var lastMove = ContinuousClock.now
    /// How far the download of the video on screen got, and when it last grew: a slow connection is not a dead one.
    @ObservationIgnored private var lastLoaded: Double = -1
    @ObservationIgnored private var lastGrowth = ContinuousClock.now
    @ObservationIgnored private var media: [String: SmileMedia] = [:]
    @ObservationIgnored private var statusObservers: [String: NSKeyValueObservation] = [:]
    @ObservationIgnored private var sizeObservers: [String: NSKeyValueObservation] = [:]
    @ObservationIgnored private var endObservers: [String: [NSObjectProtocol]] = [:]
    @ObservationIgnored private let loader: SmileMediaLoader

    private static let maxAttempts = 4

    init(loader: SmileMediaLoader) {
        self.loader = loader
    }

    /// Loads these videos (the one on screen first) and drops the others.
    func keep(_ window: [SmileMedia]) async {
        wanted = Set(window.map(\.key))
        for key in Array(players.keys) where !wanted.contains(key) { release(key) }
        for key in Array(attempts.keys) where !wanted.contains(key) { attempts[key] = nil }
        for m in window.filter({ $0.key == focused }) + window.filter({ $0.key != focused }) where players[m.key] == nil && !failed.contains(m.key) {
            media[m.key] = m
            await attach(m)
        }
    }

    private func attach(_ m: SmileMedia) async {
        let key = m.key
        guard attaching.insert(key).inserted else { return }
        defer { attaching.remove(key) }
        guard let asset = await loader.asset(m) else {
            if wanted.contains(key) { failed.insert(key) }
            return
        }
        // Swiped away meanwhile.
        guard wanted.contains(key), players[key] == nil else { return }
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = muted
        player.actionAtItemEnd = .none
        players[key] = player
        let id = ObjectIdentifier(item)
        statusObservers[key] = Self.observeStatus(item) { [weak self] status in
            Task { @MainActor in self?.statusChanged(key, id, status) }
        }
        sizeObservers[key] = Self.observeSize(item) { [weak self] size in
            Task { @MainActor in self?.sizeChanged(key, size) }
        }
        endObservers[key] = [
            Self.observeEnd(item, AVPlayerItem.didPlayToEndTimeNotification) { [weak self] in self?.onEnded?(key) },
            Self.observeEnd(item, AVPlayerItem.failedToPlayToEndTimeNotification) { [weak self] in self?.reload(key) },
        ]
        if let t = resumeAt.removeValue(forKey: key) { player.seek(to: t, completionHandler: { _ in }) }
        applyFocus()
    }

    private func statusChanged(_ key: String, _ id: ObjectIdentifier, _ status: AVPlayerItem.Status) {
        // A late word from a player already replaced.
        guard let item = players[key]?.currentItem, ObjectIdentifier(item) == id else { return }
        switch status {
        case .readyToPlay:
            ready.insert(key)
            if key == focused { lastMove = .now }
        case .failed:
            reload(key)
        default:
            break
        }
    }

    /// Loads a video again from where it was; after a few attempts it is reported as failed (a tap tries again).
    private func reload(_ key: String) {
        guard let m = media[key] else { return }
        if let t = players[key]?.currentTime(), t.isNumeric, t.seconds > 0 { resumeAt[key] = t }
        release(key)
        let n = attempts[key, default: 0] + 1
        attempts[key] = n
        guard n < Self.maxAttempts else {
            failed.insert(key)
            return
        }
        lastMove = .now
        Task {
            try? await Task.sleep(for: .milliseconds(400 * n))
            guard wanted.contains(key), players[key] == nil, !failed.contains(key) else { return }
            await attach(m)
        }
    }

    private func sizeChanged(_ key: String, _ size: CGSize) {
        guard size.width > 0, size.height > 0, players[key] != nil, sizes[key] != size else { return }
        sizes[key] = size
    }

    func release(_ key: String) {
        players[key]?.pause()
        players[key]?.replaceCurrentItem(with: nil)
        players[key] = nil
        ready.remove(key)
        statusObservers[key]?.invalidate()
        statusObservers[key] = nil
        sizeObservers[key]?.invalidate()
        sizeObservers[key] = nil
        for token in endObservers.removeValue(forKey: key) ?? [] { NotificationCenter.default.removeObserver(token) }
    }

    /// Gives videos that failed (offline, not uploaded yet) a new chance: after a sync, or on tap.
    func forgetFailures(_ key: String? = nil) {
        if let key {
            failed.remove(key)
            attempts[key] = nil
        } else {
            failed.removeAll()
            attempts.removeAll()
        }
    }

    func releaseAll() {
        focused = nil
        wanted = []
        for key in Array(players.keys) { release(key) }
    }

    /// Plays `key` (unless paused) and pauses every other player.
    func focus(_ key: String?, paused: Bool) {
        if key != focused {
            lastTime = -1
            lastLoaded = -1
            setBuffering(false)
        }
        focused = key
        self.paused = paused
        lastMove = .now
        applyFocus()
    }

    private func applyFocus() {
        for (k, p) in players {
            // The neighbours load just their start: the connection is for the video on screen.
            p.currentItem?.preferredForwardBufferDuration = k == focused ? 0 : 4
            if k == focused && !paused { p.play() } else { p.pause() }
        }
    }

    /// Twice a second while the feed is open.
    func tick() {
        guard !paused, let key = focused, !failed.contains(key), UIApplication.shared.applicationState == .active else {
            lastMove = .now
            return setBuffering(false)
        }
        guard let p = players[key] else { return setBuffering(false) }
        let t = p.currentTime().seconds
        if ready.contains(key), t.isFinite, abs(t - lastTime) > 0.05 {
            // The first reading only sets the mark.
            if lastTime >= 0 { attempts[key] = nil }
            lastTime = t
            lastMove = .now
            setBuffering(false)
        }
        let loaded = p.currentItem?.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? -1
        if loaded != lastLoaded {
            lastLoaded = loaded
            lastGrowth = .now
        }
        let still = ContinuousClock.now - lastMove
        setBuffering(ready.contains(key) && still > .seconds(1))
        // Paused by iOS (a call, another app, coming back to nowfrog): on again.
        if p.timeControlStatus == .paused { p.play() }
        let patience: Duration = .seconds(ready.contains(key) ? 8 : 15)
        if still > patience, ContinuousClock.now - lastGrowth > patience { reload(key) }
    }

    private func setBuffering(_ on: Bool) {
        if buffering != on { buffering = on }
    }

    func restart(_ key: String) {
        guard let p = players[key] else { return }
        lastMove = .now
        p.seek(to: .zero)
        p.play()
    }

    // Formed outside the main actor: KVO and NotificationCenter call these on their own threads/queues.
    nonisolated static func observeStatus(_ item: AVPlayerItem,
                                          _ onChange: @escaping @Sendable (AVPlayerItem.Status) -> Void) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { item, _ in onChange(item.status) }
    }

    nonisolated static func observeSize(_ item: AVPlayerItem,
                                        _ onChange: @escaping @Sendable (CGSize) -> Void) -> NSKeyValueObservation {
        item.observe(\.presentationSize, options: [.initial, .new]) { item, _ in onChange(item.presentationSize) }
    }

    nonisolated static func observeEnd(_ item: AVPlayerItem, _ name: Notification.Name,
                                       _ handler: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}
