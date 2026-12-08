import NowfrogCore
import SwiftUI

/// `SF/src/ui/TrackRow.tsx`: 62 pt (50 without subtitle), artwork 48/8 or a 28-wide number column on albums, title
/// 15/600 (accent when current; on colour the current track shows `speaker.wave.2.fill`), subtitle 13, trailing liked
/// heart 12 and duration 13 tabular.
struct TrackRow: View {
    let track: Track
    var playing = false
    var number: Int?
    var liked = false
    var onColor = false
    var showSubtitle = true
    /// Items of the row's "⋯" button (SF TrackMenuButton, 44 × 44): the same menu as the long press.
    var menu: AnyView?
    @Environment(\.colorScheme) private var scheme

    private var primary: Color { onColor ? SFTheme.onColorText : SFTheme.text(scheme) }
    private var secondary: Color { onColor ? SFTheme.onColorSecondary : SFTheme.secondaryText(scheme) }

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Group {
                    if playing && onColor {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 13))
                    } else {
                        Text("\(number)").font(.sf(15).monospacedDigit())
                    }
                }
                .foregroundStyle(playing && !onColor ? SFTheme.accent(scheme) : secondary)
                .frame(width: 28)
            } else {
                SFArtwork(url: track.artworkUrl, size: 48, radius: 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if playing && onColor && number == nil {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 12)).foregroundStyle(primary)
                    }
                    Text(track.title).font(.sf(15, weight: .semibold))
                        .foregroundStyle(playing && !onColor ? SFTheme.accent(scheme) : primary).lineLimit(1)
                }
                if showSubtitle {
                    Text(track.artists.joined(separator: ", ")).font(.sf(13)).foregroundStyle(secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if liked {
                Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(onColor ? SFTheme.onColorText : SFTheme.accent(scheme))
            }
            TrackDownloadBadge(trackId: track.id, onColor: onColor)
            if track.durationSec > 0 {
                Text(PlayerProgress.formatClock(Double(track.durationSec))).font(.sf(13).monospacedDigit()).foregroundStyle(secondary)
            }
            if let menu {
                Menu { menu } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17)).foregroundStyle(secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .accessibilityLabel(SFText.t("menu.moreActions", ["title": .string(track.title)]))
                .environment(\.colorScheme, onColor ? .dark : scheme)
            }
        }
        .padding(.leading, SFTheme.contentMargin)
        .padding(.trailing, menu == nil ? 10 : 6)
        .frame(minHeight: showSubtitle ? 62 : 50)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .contentShape(Rectangle())
    }
}
