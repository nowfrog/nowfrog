import NowfrogCore
import SwiftUI

/// Milestone medals (SF `ui/milestoneMedal.ts`): the symbol of each kind (Profile board, Stats board, celebration
/// badge) and the face of a reached medal.
enum MilestoneMedal {
    static func symbol(_ kind: MilestoneKind) -> String {
        switch kind {
        case .hours: "clock.fill"
        case .plays: "play.fill"
        case .streak: "flame.fill"
        case .artists: "music.mic"
        case .tracks: "music.note.list"
        case .likes: "heart.fill"
        case .playlists: "square.stack.fill"
        case .night: "moon.stars.fill"
        case .fan: "star.fill"
        case .explorer: "safari.fill"
        case .album: "headphones"
        }
    }

    /// The kind's two colours (`Celebrations.colors`, readable with a white symbol).
    static func colors(_ kind: MilestoneKind) -> (from: Color, to: Color) {
        let pair = Celebrations.colors[kind] ?? ["#FF4D5E", "#7B2FF7"]
        let from = Color(hexString: pair.first ?? "#FF4D5E")
        let to = Color(hexString: pair.count > 1 ? pair[1] : pair.first ?? "#7B2FF7")
        return (from, to)
    }
}

/// Face of a reached medal (SF `medalFace`): 135° gradient of the kind's two colours, a light gloss at the top left,
/// a white hairline and a shadow of its tint (`glow`: radius in points). Size and shape belong to the caller: this is
/// a circle filling the frame it is given.
struct MedalFace: View {
    let kind: MilestoneKind
    let glow: CGFloat

    var body: some View {
        let c = MilestoneMedal.colors(kind)
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(LinearGradient(colors: [c.from, c.to], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().fill(RadialGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0)],
                                             center: UnitPoint(x: 0.26, y: 0.18), startRadius: 0, endRadius: side * 0.55 * 1.1))
                Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1.5)
            }
        }
        .compositingGroup()
        .shadow(color: c.to.opacity(0.4), radius: glow / 2, x: 0, y: (glow / 2).rounded())
    }
}
