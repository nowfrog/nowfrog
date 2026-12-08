import NowfrogCore
import SwiftUI

/// `SF/src/ui/TrackRow.tsx`: 62 pt row, artwork 48/8, title 15 semibold, artists 13, duration 13 tabular.
struct TrackRow: View {
    let track: Track
    var playing = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            SFArtwork(url: track.artworkUrl, size: 48, radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(playing ? SFTheme.accent(scheme) : SFTheme.text(scheme)).lineLimit(1)
                Text(track.artists.joined(separator: ", ")).font(.system(size: 13))
                    .foregroundStyle(SFTheme.secondaryText(scheme)).lineLimit(1)
            }
            Spacer(minLength: 4)
            if track.durationSec > 0 {
                Text(PlayerProgress.formatClock(Double(track.durationSec))).font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(SFTheme.secondaryText(scheme))
            }
        }
        .padding(.leading, SFTheme.contentMargin)
        .padding(.trailing, 10)
        .frame(height: 62)
        .contentShape(Rectangle())
    }
}
