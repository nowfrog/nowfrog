import MediaPlayer
import NowfrogCore
import UIKit

/// Lock screen / Control Center (port of the Now Playing part of `SF/src/platform/audioEngine.ts`): play, pause,
/// toggle, next, previous, scrubbing. ±15 s skips are disabled as in Spotifrog. Commands are only forwarded.
@MainActor
final class NowPlaying {
    struct Commands {
        var play: @MainActor @Sendable () -> Void
        var pause: @MainActor @Sendable () -> Void
        var toggle: @MainActor @Sendable () -> Void
        var next: @MainActor @Sendable () -> Void
        var previous: @MainActor @Sendable () -> Void
        var seek: @MainActor @Sendable (Double) -> Void
    }

    private var artworkURL: String?
    private var artwork: MPMediaItemArtwork?

    init(_ c: Commands) {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { _ in MainActor.assumeIsolated { c.play() }; return .success }
        cc.pauseCommand.addTarget { _ in MainActor.assumeIsolated { c.pause() }; return .success }
        cc.togglePlayPauseCommand.addTarget { _ in MainActor.assumeIsolated { c.toggle() }; return .success }
        cc.nextTrackCommand.addTarget { _ in MainActor.assumeIsolated { c.next() }; return .success }
        cc.previousTrackCommand.addTarget { _ in MainActor.assumeIsolated { c.previous() }; return .success }
        cc.changePlaybackPositionCommand.addTarget { e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            MainActor.assumeIsolated { c.seek(t) }
            return .success
        }
        cc.skipForwardCommand.isEnabled = false
        cc.skipBackwardCommand.isEnabled = false
    }

    /// `rate`: speed of the displayed track (SF `speed`: a DJ entry plays stretched until its handoff), so iOS moves the
    /// elapsed time at the speed actually heard.
    func update(track: Track?, playing: Bool, position: Double, duration: Double, rate: Double = 1) {
        let center = MPNowPlayingInfoCenter.default()
        guard let track else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artists.joined(separator: ", "),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        let d = track.durationSec > 0 ? Double(track.durationSec) : duration
        if d > 0 { info[MPMediaItemPropertyPlaybackDuration] = d }
        if let album = track.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if track.artworkUrl == artworkURL, let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
        if track.artworkUrl != artworkURL { loadArtwork(track.artworkUrl) }
    }

    private func loadArtwork(_ urlString: String?) {
        artworkURL = urlString
        artwork = nil
        // a downloaded track's artwork comes from disk (offline listening), otherwise the 1200 px network image
        guard let s = urlString,
              let source = ArtworkSize.atSize(s, ArtworkSize.large, local: { OfflineArtwork.shared.local($0) }),
              let url = URL(string: source), url.scheme == "https" || url.isFileURL else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
            let art = Self.artwork(image)
            guard let self, self.artworkURL == s else { return }
            self.artwork = art
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = art
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
    }

    /// MediaPlayer asks for the image on a background queue: the handler must not be main-actor isolated (Swift 6
    /// checks the executor at the closure's entry and stops the app), so it is formed outside the actor.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
