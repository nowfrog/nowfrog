import SwiftUI
import NowfrogCore

/// What the small card over the map says about a tapped country or unit (or the country under the centre, in the
/// header): plain values, so it is drawn the same in the app and in the previews.
struct AtlasPlaceInfo: Equatable {
    struct Action: Identifiable, Equatable {
        enum Kind: Equatable {
            case photos(String)
            case places(String)
            case mark(id: String, level: AtlasMark.Level, country: String)
            case unmark(String)
            case scratch
        }

        var id: String { label }
        let kind: Kind
        let label: String
        let systemImage: String
    }

    var flag: String
    var title: String
    var subtitle: String
    /// "6 / 2,864 counties · 1 / 34 provinces", when known.
    var headline: String?
    var firstDay: String?
    var lastDay: String?
    var photos: Int?
    var days: Int?
    var actions: [Action] = []
}

/// The small card over the world map for a tapped place: flag, name, first and last visit, photos, days, and what can
/// be done (its photos, mark it, scratch it). It never leaves the map; the ✕ closes it.
struct AtlasPlaceCard: View {
    let info: AtlasPlaceInfo
    var onAction: (AtlasPlaceInfo.Action) -> Void = { _ in }
    var onClose: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                if !info.flag.isEmpty {
                    Text(info.flag).font(.system(size: 34)).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title).font(.title3.weight(.bold)).lineLimit(2)
                    Text(info.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(.white.opacity(0.1), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            if let headline = info.headline {
                Text(headline).font(.subheadline.weight(.semibold))
            }
            let facts = facts
            if !facts.isEmpty {
                HStack(spacing: 8) {
                    ForEach(facts, id: \.self) { f in fact(f.value, f.label) }
                }
            }
            if !info.actions.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(info.actions) { a in
                            Button { onAction(a) } label: {
                                Label(a.label, systemImage: a.systemImage)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(.white.opacity(0.12), in: .capsule)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .atlasCard(cornerRadius: 24)
        .accessibilityElement(children: .contain)
    }

    private struct Fact: Hashable {
        let value: String
        let label: String
    }

    private var facts: [Fact] {
        var out: [Fact] = []
        if let first = info.firstDay, let last = info.lastDay {
            out.append(Fact(value: AtlasFormat.span(first, last), label: first == last ? "visit" : "first – last visit"))
        }
        if let p = info.photos, p > 0 { out.append(Fact(value: p.formatted(), label: p == 1 ? "photo" : "photos")) }
        if let d = info.days, d > 0 { out.append(Fact(value: d.formatted(), label: d == 1 ? "day" : "days")) }
        return out
    }

    private func fact(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.white.opacity(0.08), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

/// The header over the map: the world's totals, or the country under the centre once zoomed in on it.
struct AtlasHeader: View {
    enum Content: Equatable {
        case world(countries: Int, share: String, continents: Int, regions: Int, places: Int)
        case country(flag: String, name: String, headline: String, dates: String?)
        case unexplored(flag: String, name: String, note: String)
    }

    let content: Content

    var body: some View {
        HStack(spacing: 12) {
            switch content {
            case let .world(countries, share, continents, regions, places):
                Text(countries.formatted())
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(countries == 1 ? "country" : "countries") · \(share) of the world").font(.subheadline.weight(.semibold))
                    Text("\(continents) / \(AtlasContinent.total) continents · \(regions.formatted()) \(regions == 1 ? "region" : "regions") · \(places.formatted()) \(places == 1 ? "place" : "places")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            case let .country(flag, name, headline, dates):
                Text(flag).font(.system(size: 28)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.subheadline.weight(.bold))
                    Text(headline).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    if let dates { Text(dates).font(.caption).foregroundStyle(.secondary) }
                }
            case let .unexplored(flag, name, note):
                Text(flag).font(.system(size: 28)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.subheadline.weight(.bold))
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .atlasCard(cornerRadius: 20)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows every number")
    }
}
