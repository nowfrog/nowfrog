import AppIntents
import Foundation

/// Play/Pause on the "Now playing" widget. Compiled into the app and the widget extension (the widget's button needs
/// the type); as an audio playback intent the system runs it in the app, which drives the same player the Music
/// screens use (`MusicService.togglePlayPause`), then writes the widgets' files again so the button flips.
struct ToggleMusicPlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource { "Play or Pause Music" }
    static var description: IntentDescription { IntentDescription("Plays or pauses nowfrog Music.") }
    static var isDiscoverable: Bool { false }

    #if !NOWFROG_WIDGET_EXTENSION
    @Dependency private var env: AppEnvironment
    #endif

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOWFROG_WIDGET_EXTENSION
        guard let music = await env.ensureMusic() else {
            throw NowfrogIntentError("Music isn't ready. Open nowfrog › Music once.")
        }
        // the player lost its queue (nowfrog restarted since the widget showed "Paused"): resume the last track
        if music.state.queue.current == nil {
            try await WidgetMusicPlayback.resumeLast(env: env)
            return .result()
        }
        let wasPlaying = music.state.status == .playing
        music.togglePlayPause()
        // the player answers within a moment; then the widget gets the new state at once (not after the debounce)
        for _ in 0..<10 where (music.state.status == .playing) == wasPlaying {
            try? await Task.sleep(for: .milliseconds(100))
        }
        WidgetPublisher.shared.start(env)
        WidgetPublisher.shared.publish("music button")
        #endif
        return .result()
    }
}
