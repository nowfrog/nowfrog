import SwiftUI

/// The open video's controls, part of the viewer's bars: play/pause, the time bar, sound.
struct PhotoVideoControls: View {
    let video: PhotoVideoPlayback

    var body: some View {
        HStack(spacing: 10) {
            Button { video.togglePlay() } label: {
                Image(systemName: video.playing ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(video.playing ? "Pause" : "Play")
            Text(Self.clock(video.time - video.range.lowerBound))
            Slider(value: Binding(get: { video.time }, set: { video.scrub(to: $0) }), in: video.range) { editing in
                if editing { video.scrubBegan() } else { video.scrubEnded() }
            }
            .tint(.white)
            .accessibilityLabel("Position")
            Text("-" + Self.clock(video.range.upperBound - video.time))
            Button { video.toggleMute() } label: {
                Image(systemName: video.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.body)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(video.muted ? "Unmute" : "Mute")
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.medium).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .frame(maxWidth: 620)
        .viewerGlass(.capsule)
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
