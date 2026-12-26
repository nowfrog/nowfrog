import SwiftUI
import NowfrogCore

extension View {
    /// The cards and the toolbar over the globe, the starry sky and the country map: a dark frosted panel. Liquid Glass
    /// lensed what is behind it (v2: the stars into blotches; v3: a green and blue smear of the globe across the toolbar
    /// capsule), so Atlas draws its own stable material.
    func atlasCard(cornerRadius r: CGFloat) -> some View {
        background { AtlasPanel(shape: RoundedRectangle(cornerRadius: r, style: .continuous)) }
    }

    /// The same panel as a capsule (the toolbar).
    func atlasCapsule() -> some View {
        background { AtlasPanel(shape: Capsule()) }
    }
}

/// A dark, frosted, opaque-enough panel: the same whatever is behind it.
private struct AtlasPanel<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape
            .fill(Color(red: 0.05, green: 0.07, blue: 0.12).opacity(0.72))
            .background(.ultraThinMaterial, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
    }
}

struct AtlasCountryRoute: Hashable, Identifiable {
    let id: String
}

struct AtlasUnitRoute: Hashable, Identifiable {
    let id: String
}

enum AtlasFormat {
    /// "14 Aug 2019" from "2019-08-14".
    static func day(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return s }
        return d.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n.formatted()) days" }

    /// "1,240 km".
    static func km(_ v: Double) -> String { "\(Int(v.rounded()).formatted()) km" }

    /// "14 Aug 2019 – 2 Jan 2024", or one day.
    static func span(_ first: String, _ last: String) -> String {
        first == last ? day(first) : "\(day(first)) – \(day(last))"
    }
}
