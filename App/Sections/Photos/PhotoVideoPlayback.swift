import AVFoundation
import Foundation
import Observation

/// The video open in the viewer, shared by its page (the picture) and the viewer's bars (its controls). While it is
/// open the screen may turn.
@MainActor
@Observable
final class PhotoVideoPlayback {
    /// The photo id of the video with a player on its page.
    private(set) var id: String?
    private(set) var playing = false
    /// Playing, but waiting for more of the download.
    private(set) var waiting = false
    private(set) var muted = false
    private(set) var time = 0.0
    /// What plays, in seconds: the whole video, or its trim.
    private(set) var range = 0.0...1.0
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var scrubbing = false
    @ObservationIgnored private var playAfterScrub = false
    /// Where the finger wants to be; one seek runs at a time and the next goes to the latest place asked.
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var seeking: Task<Void, Never>?

    func began(_ id: String, player: AVPlayer, range: ClosedRange<Double>) {
        self.id = id
        self.player = player
        self.range = range
        player.isMuted = muted
        time = range.lowerBound
        playing = true
        waiting = false
        scrubbing = false
        target = nil
        AppOrientation.allowLandscape(true)
    }

    /// Reads the player (told often by the page).
    func update(_ id: String) {
        guard self.id == id, let player, !scrubbing, seeking == nil else { return }
        let status = player.timeControlStatus
        set(\.playing, status != .paused)
        set(\.waiting, status == .waitingToPlayAtSpecifiedRate)
        let t = player.currentTime().seconds
        if t.isFinite { set(\.time, min(max(t, range.lowerBound), range.upperBound)) }
    }

    func ended(_ id: String) {
        guard self.id == id else { return }
        self.id = nil
        player = nil
        playing = false
        waiting = false
        target = nil
        AppOrientation.allowLandscape(false)
    }

    // MARK: Controls

    func togglePlay() { playing ? pause() : play() }

    func pause() {
        player?.pause()
        playing = false
        waiting = false
    }

    private func play() {
        guard let player else { return }
        playing = true
        // At the end: again from the start.
        if time >= range.upperBound - 0.15 {
            seek(range.lowerBound, thenPlay: true)
        } else {
            player.play()
        }
    }

    func toggleMute() {
        muted.toggle()
        player?.isMuted = muted
    }

    func scrubBegan() {
        guard !scrubbing else { return }
        playAfterScrub = playing
        scrubbing = true
        player?.pause()
    }

    func scrub(to t: Double) {
        time = min(max(t, range.lowerBound), range.upperBound)
        seek(time, thenPlay: false)
    }

    func scrubEnded() {
        guard scrubbing else { return }
        scrubbing = false
        seek(time, thenPlay: playAfterScrub && time < range.upperBound - 0.15)
    }

    private func seek(_ t: Double, thenPlay: Bool) {
        time = t
        target = t
        resume = thenPlay
        guard seeking == nil else { return }
        seeking = Task {
            while let t = target, let player {
                target = nil
                // Near enough while the finger moves, exact where it stops.
                let slack = scrubbing ? CMTime(seconds: 0.1, preferredTimescale: 600) : .zero
                await player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack)
            }
            seeking = nil
            if resume, !scrubbing { player?.play() }
            resume = false
            if !scrubbing, let player { playing = player.timeControlStatus != .paused }
        }
    }

    @ObservationIgnored private var resume = false

    /// Only real changes reach the views (this runs ten times a second).
    private func set<T: Equatable>(_ key: ReferenceWritableKeyPath<PhotoVideoPlayback, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }
}
