import Foundation
import Observation

/// The video open in the viewer, shared by its page and the viewer's bars: while it plays the bars are gone (only the
/// player's own controls, on a tap) and the screen may turn; paused, the bars come back.
@MainActor
@Observable
final class PhotoVideoPlayback {
    /// The photo id of the video with a player on its page.
    private(set) var id: String?
    private(set) var playing = false
    @ObservationIgnored private var pausedSince: ContinuousClock.Instant?

    func began(_ id: String) {
        self.id = id
        playing = true
        pausedSince = nil
        AppOrientation.allowLandscape(true)
    }

    /// Told often how the player is doing. Scrubbing pauses the player for a moment, so only a pause that lasts counts.
    func update(_ id: String, running: Bool) {
        guard self.id == id else { return }
        if running {
            pausedSince = nil
            if !playing { playing = true }
        } else if playing {
            let now = ContinuousClock.now
            if let since = pausedSince {
                if now - since > .milliseconds(500) { playing = false }
            } else {
                pausedSince = now
            }
        }
    }

    func ended(_ id: String) {
        guard self.id == id else { return }
        self.id = nil
        playing = false
        AppOrientation.allowLandscape(false)
    }
}
