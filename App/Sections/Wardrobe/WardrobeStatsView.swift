import SwiftUI
import NowfrogCore

// MARK: Stats

struct WardrobeStatsPage: View {
    @Binding var page: WardrobePage
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.wardrobe
        let s = model.summary()
        List {
            PageSearchSection(grouped: true)
            Section {
                SectionPagePicker(title: "View", selection: $page)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    tile("\(s.itemCount)", "Items", "tshirt")
                    tile(value(s.totalValue), "Closet value", "eurosign")
                    tile("\(model.snapshot.looks.count)", "Looks", "square.on.square")
                    tile("\(s.favoriteCount)", "Favourites", "heart")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if !s.byCategory.isEmpty {
                Section("By Category") {
                    ForEach(s.byCategory, id: \.category) { c in
                        bar(Label(c.category.title, systemImage: c.category.symbol), count: c.count, total: s.itemCount)
                    }
                }
            }
            if !s.byColor.isEmpty {
                Section("By Colour") {
                    ForEach(s.byColor.prefix(10), id: \.color) { c in
                        bar(HStack(spacing: 8) {
                            WardrobeColorDots(colors: [c.color])
                            Text(c.color.capitalized)
                        }, count: c.count, total: s.itemCount)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func value(_ totals: [String: Decimal]) -> String {
        if totals.isEmpty { return "—" }
        return totals.sorted { $0.key < $1.key }.map { $0.value.money($0.key) }.joined(separator: " + ")
    }

    private func tile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Color(hex: 0xff6fae))
            Text(value).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.footnote).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func bar<L: View>(_ label: L, count: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                label
                Spacer()
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { geo in
                Capsule().fill(Color(hex: 0xff6fae).opacity(0.8))
                    .frame(width: geo.size.width * CGFloat(count) / CGFloat(max(total, 1)))
            }
            .frame(height: 5)
        }
    }
}
