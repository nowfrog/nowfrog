import NowfrogCore
import SwiftUI

/// `SF/src/ui/MiniPlayer.tsx`: artwork 36/8 (28/6 inline), title 15 semibold, artists 13, play/pause and next 40×40.
struct MiniPlayerAccessory: View {
    let music: MusicService
    var onOpen: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let track = music.state.queue.current {
            let inline = placement == .inline
            HStack(spacing: inline ? 8 : 10) {
                SFArtwork(url: track.artworkUrl, size: inline ? 28 : 36, radius: inline ? 6 : 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                    if !inline {
                        Text(music.state.status == .error ? (music.state.errorMessage ?? "") : track.artists.joined(separator: ", "))
                            .font(.system(size: 13))
                            .foregroundStyle(music.state.status == .error ? SFTheme.accent(scheme) : SFTheme.secondaryText(scheme))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if music.state.status == .loading {
                    ProgressView().frame(width: 40, height: 40)
                } else {
                    button(music.state.status == .playing ? "pause.fill" : "play.fill",
                           SFText.t(music.state.status == .playing ? "player.pause" : "common.play")) { music.togglePlayPause() }
                }
                if !inline { button("forward.fill", SFText.t("player.next")) { music.next() } }
            }
            .padding(.leading, inline ? 10 : 12)
            .padding(.trailing, inline ? 2 : 6)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(track.title), \(track.artists.joined(separator: ", "))")
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(SFTheme.text(scheme)).frame(width: 40, height: 40)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension View {
    /// The mini player as the tab bar's bottom accessory, only while something is in the queue.
    @ViewBuilder
    func musicAccessory(_ music: MusicService?, open: @escaping () -> Void) -> some View {
        if let music, music.state.queue.current != nil {
            tabViewBottomAccessory { MiniPlayerAccessory(music: music, onOpen: open) }
        } else {
            self
        }
    }
}
