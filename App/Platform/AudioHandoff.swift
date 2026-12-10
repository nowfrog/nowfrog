import AVFoundation
import NowfrogCore

/// Hands the audio session from nowfrog's music player to a recorder or a clip player, and back.
///
/// nowfrog's music and a recording share one audio session, so starting a recording does not interrupt the music by
/// itself (the system only interrupts other apps): `begin` makes the music yield (it pauses as for an interruption and
/// forgets any pending "resume after the call") and remembers the track; `end` puts the session back to playback (as
/// the music engine expects) and, with `resumeAfter`, resumes that track if nothing else moved it meanwhile. When
/// nowfrog's music was never opened, `end` releases the session so another app's audio (Apple Music, a podcast) gets
/// its "resume" from the system (only with `resumeAfter`).
@MainActor
final class AudioHandoff {
    /// Voice Memos resumes the music after a recording or a memo; the Journal leaves it paused.
    let resumeAfter: Bool
    private var pausedTrack: String?
    private var pausedMusic = false
    private(set) var active = false

    init(resumeAfter: Bool = true) {
        self.resumeAfter = resumeAfter
    }

    func begin(music: MusicService?) async {
        guard !active else { return }
        active = true
        guard let music else { return }
        if let track = await music.yieldAudio() {
            pausedTrack = track
            pausedMusic = true
        }
    }

    func end(music: MusicService?) async {
        guard active else { return }
        active = false
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        if pausedMusic, let music {
            pausedMusic = false
            let state = await music.player.state
            if resumeAfter, state.status == .paused, let id = pausedTrack, state.queue.current?.id == id {
                await music.player.resume()
            }
        } else if music == nil {
            try? session.setActive(false, options: resumeAfter ? .notifyOthersOnDeactivation : [])
        }
        pausedMusic = false
        pausedTrack = nil
    }
}
