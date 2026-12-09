import NowfrogCore
import SwiftUI

/// `SF/src/ui/MiniPlayer.tsx` (dossier §2.3): artwork 36/8 (28/6 inline), title 15/600, artists 13 (the error in
/// accent), play/pause and next 40×40 with 22 pt symbols, pressed opacity 0.5. Tap opens Now Playing with the cover
/// flying from this artwork (measured in the window); swipe up opens it sliding with the finger's speed. The artwork
/// is hidden while its cover is in Now Playing.
struct MiniPlayerAccessory: View {
    let music: MusicService
    let presentation: PlayerPresentation
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.colorScheme) private var scheme
    @Environment(\.musicEffects) private var effects

    private static let swipeOpenDistance = 24.0
    private static let swipeOpenVelocity = 400.0

    var body: some View {
        if let track = music.state.queue.current {
            let inline = placement == .inline
            let radius: CGFloat = inline ? 6 : 8
            let status = music.state.status
            HStack(spacing: inline ? 8 : 10) {
                SFArtwork(url: track.artworkUrl, size: inline ? 28 : 36, radius: radius)
                    .background(FrameProbe { probe in
                        presentation.miniProbe = probe
                        presentation.miniRadius = radius
                    })
                    .opacity(presentation.hidesMiniArtwork ? 0 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    if inline {
                        // inline (tab bar minimised): the waves right after the title
                        HStack(spacing: 6) {
                            Text(track.title).font(.sf(15, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                            waves(count: 4, height: 10, barWidth: 2, gap: 1.5)
                        }
                    } else {
                        Text(track.title).font(.sf(15, weight: .semibold)).foregroundStyle(SFTheme.text(scheme)).lineLimit(1)
                    }
                    if !inline {
                        Text(status == .error ? (music.state.errorMessage ?? "") : track.artists.joined(separator: ", "))
                            .font(.sf(13))
                            .foregroundStyle(status == .error ? SFTheme.accent(scheme) : SFTheme.secondaryText(scheme))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Sound Waves (Settings › Appearance): centred vertically, before the buttons; paused they fade, the place stays
                if !inline && effects.waves { waves(count: 5, height: 12, barWidth: 2.5, gap: 2) }
                if status == .loading {
                    ProgressView().tint(SFTheme.text(scheme)).frame(width: 40, height: 40)
                } else {
                    button(status == .playing ? "pause.fill" : "play.fill",
                           SFText.t(status == .playing ? "player.pause" : "common.play")) { music.togglePlayPause() }
                }
                if !inline { button("forward.fill", SFText.t("player.next")) { music.next() } }
            }
            .padding(.leading, inline ? 10 : 12)
            .padding(.trailing, inline ? 2 : 6)
            .contentShape(Rectangle())
            .onTapGesture { open(slide: false, velocity: 0) }
            .gesture(DragGesture(minimumDistance: 12).onEnded { v in
                // only upwards (activeOffsetY −12) and not sideways (failOffsetX ±20)
                guard abs(v.translation.width) <= 20 else { return }
                if v.translation.height < -Self.swipeOpenDistance || v.velocity.height < -Self.swipeOpenVelocity {
                    open(slide: true, velocity: v.velocity.height)
                }
            })
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(track.title), \(track.artists.joined(separator: ", "))")
            .accessibilityHint(SFText.t("player.openHint"))
            .accessibilityAction { open(slide: false, velocity: 0) }
        }
    }

    /// SF WAVES_REGULAR / WAVES_INLINE in the accent colour; in front only with no modal above (Now Playing, sheets).
    @ViewBuilder
    private func waves(count: Int, height: CGFloat, barWidth: CGFloat, gap: CGFloat) -> some View {
        if effects.waves {
            let ui = music.ui
            let focused = !presentation.isOpen && !ui.showSettings && ui.addToPlaylist == nil
            WavesView(count: count, active: BeatEffects.wavesActive(waves: effects.waves, playing: music.state.status == .playing, focused: focused),
                      color: SFTheme.accent(scheme), height: height, barWidth: barWidth, gap: gap, hub: music.spectrum)
        }
    }

    private func open(slide: Bool, velocity: Double) {
        presentation.open(slide: slide, velocity: velocity, transitions: effects.transitions, fullCover: effects.fullCover)
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(SFTheme.text(scheme)).frame(width: 40, height: 40)
        }
        .buttonStyle(PressOpacityStyle(pressed: 0.5))
        .accessibilityLabel(label)
    }
}

extension View {
    /// The mini player as the tab bar's bottom accessory, only while something is in the queue. The accessory is
    /// always attached and only enabled or not: an `if` here gave the TabView a different identity when the first track
    /// started, so every tab was rebuilt (Home jumped back to the top on a tap in Recently Played).
    @ViewBuilder
    func musicAccessory(_ music: MusicService?, _ presentation: PlayerPresentation) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: music?.state.queue.current != nil) {
                if let music { MiniPlayerAccessory(music: music, presentation: presentation) }
            }
        } else if let music, music.state.queue.current != nil {
            tabViewBottomAccessory { MiniPlayerAccessory(music: music, presentation: presentation) }
        } else {
            self
        }
    }
}
