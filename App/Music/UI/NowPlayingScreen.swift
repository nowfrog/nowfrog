import NowfrogCore
import SwiftUI

/// In riproduzione v0 (`SF/src/app/player.tsx`): always dark (#060608) with the blurred cover behind (scrim 0.45),
/// grabber, "Playing from", artwork 14 pt corners with shadow, title/artist 22, scrubber, times 12 semibold,
/// transport shuffle · back 32 · play 44 · forward 32 · repeat. Margins 28.
struct NowPlayingScreen: View {
    let music: MusicService
    @Environment(\.dismiss) private var dismiss
    @State private var scrub: Double?

    var body: some View {
        let state = music.state
        let track = state.queue.current
        ZStack {
            SFTheme.nowPlayingBackground.ignoresSafeArea()
            if let art = track?.artworkUrl.flatMap(URL.init(string:)) {
                AsyncImage(url: art) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.clear }
                    .scaleEffect(1.6).blur(radius: 60).ignoresSafeArea()
                    .overlay(LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.65), .black.opacity(0.95)],
                                            startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            }
            if let track {
                content(track, state)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "music.note").font(.system(size: 40)).foregroundStyle(SFTheme.playerSecondary)
                    Text(SFText.t("player.empty.title")).font(.headline).foregroundStyle(.white)
                    Text(SFText.t("player.empty.message")).foregroundStyle(SFTheme.playerSecondary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func content(_ track: Track, _ state: PlayerState) -> some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.white.opacity(0.35)).frame(width: 38, height: 5).padding(.vertical, 6)
                .contentShape(Rectangle()).onTapGesture { dismiss() }
            if let ctx = state.queue.playContext, ctx.type != .search, !ctx.title.isEmpty {
                Text((ctx.type == .radio || ctx.type == .autoplay ? ctx.title : SFText.t("player.from", ["title": .string(ctx.title)])).uppercased())
                    .font(.system(size: 12, weight: .semibold)).tracking(0.3).foregroundStyle(SFTheme.playerSecondary)
                    .lineLimit(1).padding(.top, 4).padding(.bottom, 16)
            } else {
                Spacer().frame(height: 36)
            }
            GeometryReader { g in
                let side = min(g.size.width, g.size.height)
                SFArtwork(url: track.artworkUrl, size: side, radius: SFTheme.bigArtRadius)
                    .shadow(color: .black.opacity(0.35), radius: 28, y: 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 120)
            VStack(alignment: .leading, spacing: 0) {
                Text(track.title).font(.system(size: 22, weight: .semibold)).tracking(-0.3).foregroundStyle(.white).lineLimit(1)
                Text(track.artists.joined(separator: ", ")).font(.system(size: 22)).tracking(-0.3)
                    .foregroundStyle(SFTheme.playerSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)
            scrubber(track)
            transport(state)
            if state.status == .error, let message = state.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white).padding(.top, 10)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, SFTheme.playerMargin)
    }

    private func scrubber(_ track: Track) -> some View {
        let duration = track.durationSec > 0 ? Double(track.durationSec) : music.duration
        let position = scrub ?? music.position
        return VStack(spacing: 4) {
            GeometryReader { g in
                let fraction = duration > 0 ? min(1, max(0, position / duration)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                    Capsule().fill(Color.white).frame(width: g.size.width * fraction)
                }
                .frame(height: scrub == nil ? 4 : 8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in if duration > 0 { scrub = min(duration, max(0, v.location.x / g.size.width * duration)) } }
                    .onEnded { _ in if let s = scrub { music.seek(to: s) }; scrub = nil })
            }
            .frame(height: 30)
            HStack {
                Text(PlayerProgress.formatClock(position))
                Spacer()
                Text(PlayerProgress.formatRemaining(position, duration))
            }
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(SFTheme.playerTertiary)
        }
        .padding(.top, 14)
    }

    private func transport(_ state: PlayerState) -> some View {
        HStack {
            mode(state.queue.shuffle ? "shuffle" : "shuffle", on: state.queue.shuffle, label: SFText.t("common.shuffle")) {
                Task { await music.player.setShuffle(!state.queue.shuffle) }
            }
            Spacer()
            big("backward.fill", 32, SFText.t("player.previous")) { music.previous() }
            Spacer()
            Button { music.togglePlayPause() } label: {
                Group {
                    if state.status == .loading { ProgressView().tint(.white) } else {
                        Image(systemName: state.status == .playing ? "pause.fill" : "play.fill").font(.system(size: 44)).foregroundStyle(.white)
                    }
                }
                .frame(width: 84, height: 72)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SFText.t(state.status == .playing ? "player.pause" : "common.play"))
            Spacer()
            big("forward.fill", 32, SFText.t("player.next")) { music.next() }
            Spacer()
            mode(state.queue.repeatMode == .one ? "repeat.1" : "repeat", on: state.queue.repeatMode != .off,
                 label: SFText.t(state.queue.repeatMode == .one ? "queue.repeatOne" : "queue.repeat")) {
                Task { await music.player.cycleRepeat() }
            }
        }
        .padding(.top, 14)
    }

    private func big(_ symbol: String, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).foregroundStyle(.white).frame(width: 72, height: 64)
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    private func mode(_ symbol: String, on: Bool, label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(on ? SFTheme.darkAccent : SFTheme.playerSecondary).frame(width: 40, height: 44)
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}
