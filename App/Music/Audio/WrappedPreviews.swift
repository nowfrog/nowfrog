import AVFoundation
import NowfrogCore
import Observation
import os
import SwiftUI
import UIKit

/// Music of the year in review (port of the preview part of `SF/src/core/player/controller.ts`: beginPreviews,
/// startPreview, stopPreview, endPreview, PreviewHold). One instance per Wrapped opening.
///
/// - `begin` holds the queue: the main player is paused where it is (no row in `plays`, queue unchanged) and
///   MusicService keeps it held (its interruption handler never resumes it meanwhile).
/// - `start` plays a piece of a track from ~30% of its duration on a separate AVPlayer, with fades: the downloaded file
///   first, else the stream (offline and not downloaded = silent card, false). The latest call wins (`gen`): a
///   superseded start never sounds. The same track twice in a row keeps playing.
/// - `stop` fades out the preview, the queue stays held; `end` stops it and resumes the queue, same position, only if
///   it was playing (or loading) at `begin`.
/// - System interruptions (call, alarm, Siri) and the headphones being unplugged stop the preview at once and are
///   reported through `onInterruption` / `interrupted` (SF player.onInterruption, useAudioInterruption): nothing
///   restarts by itself.
@MainActor
@Observable
final class WrappedPreviews {
    /// Where a preview starts, as a fraction of the duration (usually the chorus).
    nonisolated static let fromFraction = 0.3
    nonisolated static let fadeInMs = 800
    nonisolated static let fadeOutMs = 600
    /// A user command on the queue (lock screen, mini player) closes the preview with a short fade.
    nonisolated static let commandFadeMs = 200
    /// Longest wait to have the track ready (file or stream); past it the card stays silent.
    nonisolated static let loadTimeoutMs = 8_000
    nonisolated private static let fadeSteps = 8
    nonisolated private static let log = Logger(subsystem: "com.nowfrog.app", category: "wrapped-audio")

    /// True from an interruption's start to its end (or the app coming back from the background): the screen pauses
    /// the story and starts no preview meanwhile (the helper `wrappedMusic` already holds them back).
    private(set) var interrupted = false
    /// Interruptions as they happen, after the preview is stopped: `true` at the start (pause the story), `false` at
    /// the end (the story stays paused until a tap, as in Spotifrog). Unplugged headphones send `true` then `false`.
    @ObservationIgnored var onInterruption: (@MainActor (_ began: Bool) -> Void)?

    private let music: MusicService
    private let player = AVPlayer()
    private let tokens = NotificationTokens()
    /// Token of the preview calls (start, stop, end, interruption): the latest wins.
    @ObservationIgnored private var gen = 0
    /// The queue is held (begin done, end not yet).
    @ObservationIgnored private var held = false
    @ObservationIgnored private var beginTask: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// The queue was playing (or loading) at begin: end resumes it.
    @ObservationIgnored private var wasPlaying = false
    /// Queue track at begin: end resumes only if it is still the current one.
    @ObservationIgnored private var holdTrackId: String?
    /// Track of the latest start, nil after stop or a failed load.
    @ObservationIgnored private var wantedId: String?
    /// Preview track given to the AVPlayer with play and not stopped yet.
    @ObservationIgnored private var soundingId: String?
    @ObservationIgnored private var level: Float = 0
    @ObservationIgnored private var fadeToken = 0
    @ObservationIgnored private var fadingOut = false
    @ObservationIgnored private var rampTask: Task<Bool, Never>?
    @ObservationIgnored private var sessionReady = false

    init(music: MusicService) {
        self.music = music
        player.volume = 0
        let foreground = UIApplication.willEnterForegroundNotification
        tokens.list = Self.observe(foreground: foreground) { [weak self] event in self?.handle(event) }
    }

    /// Something is sounding or loading (a remote Play then only stops it; without, Play resumes the queue).
    var isActive: Bool { soundingId != nil || wantedId != nil }

    // MARK: API

    /// Holds the queue without playing anything (intro, cards without music). Idempotent; a closing in progress
    /// finishes first. Returns with the main player paused.
    func begin() async {
        while let c = closing { await c.value }
        if held { return }
        if let b = beginTask {
            await b.value
            return
        }
        let task = Task { await self.hold() }
        beginTask = task
        await task.value
    }

    /// Fades out what is sounding and plays `track` from `fromFraction` of its duration with a `fadeInMs` fade-in.
    /// Holds the queue first if `begin` was not called. False if the track cannot be loaded within
    /// `loadTimeoutMs`, during an interruption, or if a later call superseded this one.
    @discardableResult
    func start(_ track: Track, fromFraction: Double = WrappedPreviews.fromFraction,
               fadeInMs: Int = WrappedPreviews.fadeInMs) async -> Bool {
        while let c = closing { await c.value }
        // the same preview already sounds (two cards in a row with the same track): it goes on. Checked before
        // bumping `gen`, so a start of the same track still fading in finishes its fade.
        if held && soundingId == track.id && !fadingOut {
            wantedId = track.id
            return true
        }
        gen += 1
        let g = gen
        await begin()
        guard g == gen, held, !interrupted else { return false }
        wantedId = track.id
        await silence(fadeOutMs: Self.fadeOutMs)
        guard g == gen else { return false }
        let deadline = ContinuousClock.now + .milliseconds(Self.loadTimeoutMs)
        guard let item = await loadItem(track, gen: g, deadline: deadline) else {
            if g == gen { wantedId = nil }
            return false
        }
        guard g == gen, player.currentItem === item else { return false }
        let duration = Self.duration(of: track, item: item)
        let fraction = min(0.9, max(0, fromFraction))
        soundingId = track.id
        level = 0
        fadingOut = false
        seekAndPlay(from: duration * fraction)
        // the fade starts when sound comes out (a stream may buffer after the seek), at most 2 s later
        let soundBy = min(deadline, ContinuousClock.now + .seconds(2))
        let player = self.player
        _ = await poll(until: soundBy, gen: g) { player.timeControlStatus == .playing ? true : nil }
        guard g == gen else { return false }
        await ramp(to: 1, ms: fadeInMs)
        return true
    }

    /// Fades out and stops the preview, and cancels a start in progress; the queue stays paused and held. Nothing to
    /// do without a hold.
    func stop(fadeOutMs: Int = WrappedPreviews.fadeOutMs) async {
        if let c = closing {
            await c.value
            return
        }
        guard held || beginTask != nil else { return }
        gen += 1
        wantedId = nil
        await silence(fadeOutMs: fadeOutMs)
    }

    /// Closes the previews (idempotent): fades out and stops the preview and resumes the queue from the same
    /// position if it was playing at `begin`.
    func end() async {
        await close(resume: true, fadeOutMs: Self.fadeOutMs)
    }

    /// `end` without the automatic resume (a user command on the queue: MusicService acts on it right after).
    /// A later `start` or `begin` holds the queue again.
    func close(resume: Bool, fadeOutMs: Int) async {
        if let c = closing {
            await c.value
            return
        }
        guard held || beginTask != nil else { return }
        let task = Task { await self.finish(resume: resume, fadeOutMs: fadeOutMs) }
        closing = task
        await task.value
    }

    // MARK: hold

    private func hold() async {
        let info = await music.holdQueue(for: self)
        wasPlaying = info.wasPlaying
        holdTrackId = info.trackId
        held = true
    }

    private func finish(resume: Bool, fadeOutMs: Int) async {
        if let b = beginTask { await b.value }
        gen += 1
        wantedId = nil
        await silence(fadeOutMs: fadeOutMs)
        if soundingId != nil { halt() }
        player.replaceCurrentItem(with: nil)
        let resumeQueue = resume && wasPlaying
        let trackId = holdTrackId
        held = false
        beginTask = nil
        wasPlaying = false
        holdTrackId = nil
        await music.releaseQueue(for: self, resume: resumeQueue, trackId: trackId)
        closing = nil
    }

    // MARK: loading

    /// Puts the track in the AVPlayer, ready to play: the downloaded file first, else the stream (one attempt).
    private func loadItem(_ track: Track, gen g: Int, deadline: ContinuousClock.Instant) async -> AVPlayerItem? {
        activateSession()
        let folder = music.tracksFolder
        let name = DownloadFiles.fileName(for: track.id)
        if folder.exists(name) {
            let item = AVPlayerItem(url: folder.file(name))
            if await prepare(item, gen: g, deadline: deadline) { return item }
            guard g == gen else { return nil }
            Self.log.error("downloaded file not playable: \(name, privacy: .public)")
        }
        let remaining = deadline - ContinuousClock.now
        guard remaining > .zero else { return nil }
        let streams = music.streamCache
        let id = track.id
        let info = await Self.firstOf(timeout: remaining) { () async -> StreamInfo? in
            try? await streams.get(id)
        }
        guard g == gen, let info, let url = URL(string: info.url) else { return nil }
        let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: info.mimeType])
        let item = AVPlayerItem(asset: asset)
        if await prepare(item, gen: g, deadline: deadline) { return item }
        if item.status == .failed {
            // expired or refused URL: the next one is fresh
            Task { await streams.invalidate(id) }
        }
        return nil
    }

    /// Waits for `item` to be ready (polled, no AVFoundation callback); a failed, late or superseded item is removed.
    private func prepare(_ item: AVPlayerItem, gen g: Int, deadline: ContinuousClock.Instant) async -> Bool {
        player.pause()
        player.volume = 0
        player.replaceCurrentItem(with: item)
        let ok = await poll(until: deadline, gen: g) {
            switch item.status {
            case .readyToPlay: return true
            case .failed: return false
            default: return nil
            }
        }
        if !ok && player.currentItem === item { player.replaceCurrentItem(with: nil) }
        return ok
    }

    /// Checks `check` every 50 ms until it answers, the deadline passes (false) or another call supersedes this one.
    private func poll(until deadline: ContinuousClock.Instant, gen g: Int, _ check: () -> Bool?) async -> Bool {
        while true {
            if g != gen || Task.isCancelled { return false }
            if let answer = check() { return answer }
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Synchronous on purpose: in an async function Swift would pick the async `seek(to:)` overload.
    private func seekAndPlay(from seconds: Double) {
        player.volume = 0
        if seconds > 0 {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            player.seek(to: time)
        }
        player.play()
    }

    private static func duration(of track: Track, item: AVPlayerItem) -> Double {
        if track.durationSec > 0 { return Double(track.durationSec) }
        let seconds = item.duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }

    /// Same session as the AudioEngine (playback, long-form): needed when the queue never played in this run.
    private func activateSession() {
        guard !sessionReady else { return }
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try s.setActive(true)
            sessionReady = true
        } catch {
            Self.log.error("session: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: fades

    /// Fades the preview from its current level to `target` in `fadeSteps` steps. False if another fade (or a stop)
    /// interrupted it.
    @discardableResult
    private func ramp(to target: Float, ms: Int) async -> Bool {
        fadeToken += 1
        let token = fadeToken
        rampTask?.cancel()
        rampTask = nil
        guard ms > 0 else {
            level = target
            player.volume = target
            return true
        }
        let from = level
        let steps = Self.fadeSteps
        let stepMs = max(1, ms / steps)
        let task = Task { [weak self] () -> Bool in
            for i in 1...steps {
                try? await Task.sleep(for: .milliseconds(stepMs))
                guard let self, !Task.isCancelled, self.fadeToken == token, self.soundingId != nil else { return false }
                let value = i == steps ? target : from + (target - from) * Float(i) / Float(steps)
                self.level = value
                self.player.volume = value
            }
            return true
        }
        rampTask = task
        let done = await task.value
        return done && fadeToken == token
    }

    /// Fades out and stops the sounding preview (an interrupted fade is finished by whoever interrupted it).
    private func silence(fadeOutMs ms: Int) async {
        guard let id = soundingId else { return }
        fadingOut = true
        guard await ramp(to: 0, ms: ms), soundingId == id else { return }
        halt()
    }

    /// Stops the preview at once.
    private func halt() {
        fadeToken += 1
        rampTask?.cancel()
        rampTask = nil
        soundingId = nil
        fadingOut = false
        level = 0
        player.pause()
        player.volume = 0
        player.replaceCurrentItem(with: nil)
    }

    // MARK: interruptions

    private enum AudioEvent: Sendable { case began, ended, routeLost, foreground }

    private func handle(_ event: AudioEvent) {
        switch event {
        case .began:
            cut()
            sessionReady = false
            interrupted = true
            onInterruption?(true)
        case .ended:
            guard interrupted else { return }
            interrupted = false
            onInterruption?(false)
        case .routeLost:
            // headphones gone while a preview sounds: stopped, reported as an interruption already over
            guard isActive else { return }
            cut()
            onInterruption?(true)
            onInterruption?(false)
        case .foreground:
            // iOS does not guarantee the end of an interruption that began in the background
            interrupted = false
        }
    }

    /// Stops the preview and cancels a start in progress (the queue stays held).
    private func cut() {
        gen += 1
        wantedId = nil
        halt()
    }

    /// NotificationCenter calls these blocks on the main queue, but they are formed here, outside the actor, so they
    /// are not main-actor closures (Swift 6 checks the executor at a closure's entry).
    private nonisolated static func observe(foreground: Notification.Name,
                                            _ onEvent: @escaping @MainActor @Sendable (AudioEvent) -> Void) -> [NSObjectProtocol] {
        let nc = NotificationCenter.default
        var list: [NSObjectProtocol] = []
        list.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init)
            let event: AudioEvent
            if type == .began {
                event = .began
            } else if type == .ended {
                event = .ended
            } else {
                return
            }
            MainActor.assumeIsolated { onEvent(event) }
        })
        list.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { n in
            let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = raw.flatMap(AVAudioSession.RouteChangeReason.init)
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { onEvent(.routeLost) }
        })
        list.append(nc.addObserver(forName: foreground, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { onEvent(.foreground) }
        })
        return list
    }

    /// Resolves with `op`'s result or nil after `timeout`, whichever comes first (`op` is left to finish on its own).
    private nonisolated static func firstOf<T: Sendable>(timeout: Duration,
                                                         _ op: @escaping @Sendable () async -> T?) async -> T? {
        await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            let once = ResumeOnce<T?>(c)
            Task {
                let value = await op()
                once.resume(value)
            }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }
}

/// Observers removed when the previews go away.
private final class NotificationTokens {
    var list: [NSObjectProtocol] = []
    deinit { for t in list { NotificationCenter.default.removeObserver(t) } }
}

/// A continuation resumed once by whichever of two tasks comes first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ c: CheckedContinuation<T, Never>) { continuation = c }

    func resume(_ value: T) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

// MARK: SwiftUI

extension View {
    /// Music of the Wrapped cards (SF `useWrappedMusic`): when the card's track changes its preview starts
    /// (`previews.start`, latest wins, same track = keeps playing); no track, `active` false (app in the background,
    /// story not begun, closing) or an interruption in progress stop it without resuming the queue. On disappear
    /// `end()` resumes what was playing before. Calls are not awaited: the previews keep the latest.
    func wrappedMusic(_ previews: WrappedPreviews, track: Track?, active: Bool) -> some View {
        modifier(WrappedMusicModifier(previews: previews, track: track, active: active))
    }
}

private struct WrappedMusicModifier: ViewModifier {
    let previews: WrappedPreviews
    let track: Track?
    let active: Bool

    private var wanted: Track? { active && !previews.interrupted ? track : nil }

    func body(content: Content) -> some View {
        content
            .onChange(of: wanted?.id, initial: true) { _, id in
                let previews = self.previews
                if let next = wanted, next.id == id {
                    Task { await previews.start(next) }
                } else {
                    Task { await previews.stop() }
                }
            }
            .onDisappear {
                let previews = self.previews
                Task { await previews.end() }
            }
    }
}
