import AVFoundation
import NowfrogCore

/// Hands the audio session from nowfrog's music player to a recorder or a clip player, and back.
///
/// nowfrog's music and a recording share one audio session, so starting a recording does not interrupt the music by
/// itself (the system only interrupts other apps): `begin` pauses the queue if it is playing and remembers the track;
/// `end` puts the session back to playback (as the music engine expects) and resumes that track if nothing else moved
/// it meanwhile. When nowfrog's music was never opened, `end` releases the session so another app's audio
/// (Apple Music, a podcast) gets its "resume" from the system.
@MainActor
final class AudioHandoff {
    private var pausedTrack: String?
    private var pausedMusic = false
    private(set) var active = false

    func begin(music: MusicService?) async {
        guard !active else { return }
        active = true
        guard let music else { return }
        let state = await music.player.state
        if state.status == .playing || state.status == .loading {
            pausedTrack = state.queue.current?.id
            pausedMusic = true
            await music.player.pause()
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
            if state.status == .paused, let id = pausedTrack, state.queue.current?.id == id {
                await music.player.resume()
            }
        } else if music == nil {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        pausedMusic = false
        pausedTrack = nil
    }
}
