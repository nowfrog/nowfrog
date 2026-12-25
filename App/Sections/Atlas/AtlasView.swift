import SwiftUI
import UIKit
import NowfrogCore

/// Library › Atlas: a globe of the places Andrea's photos were taken in (green, deeper with more days; or flags),
/// with the counters on a glass panel. Tap a country to fly there and open its map.
struct AtlasView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @AppStorage("atlas.style") private var style: AtlasStyle = .green
    @State private var year: Int?
    @State private var texture: UIImage?
    @State private var focus: AtlasFocus?
    @State private var focusToken = 0
    @State private var country: AtlasCountryRoute?
    @State private var showList = false
    @State private var note: String?

    private var model: AtlasModel { env.atlas }

    var body: some View {
        content
            .navigationTitle("Atlas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .navigationDestination(item: $country) { r in AtlasCountryView(countryID: r.id, year: year) }
            .navigationDestination(isPresented: $showList) { AtlasListView(year: year) }
            .task { model.start() }
            .task(id: textureKey) { await makeTexture() }
    }

    @ViewBuilder
    private var content: some View {
        if let file = model.file, !file.units.isEmpty {
            let stats = AtlasStats.compute(file, year: year)
            ZStack(alignment: .bottom) {
                Color(.systemGroupedBackground).ignoresSafeArea()
                AtlasGlobe(texture: texture, focus: focus, dark: scheme == .dark) { tapped($0, stats) }
                    .ignoresSafeArea(edges: .bottom)
                    .overlay {
                        if texture == nil { ProgressView() }
                    }
                    .accessibilityLabel("Globe of the places in your photos")
                    .accessibilityHint("Drag to turn, pinch to zoom, tap a country to open it")
                panel(stats)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        } else if model.loading || !model.loadedOnce {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("No Places Yet", systemImage: "globe.europe.africa")
            } description: {
                Text(model.error ?? "Places appear here once the PC script has run on photos that have a location.")
            }
        }
    }

    private func panel(_ s: AtlasStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            Text(s.summary)
                .font(.headline)
                .contentTransition(.numericText())
            if let top = s.countries.first(where: { $0.id == "ITA" }) ?? s.countries.first {
                Text("\(top.headline) · \(top.regions) / \(top.totalRegions) \(top.regionLabel)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let first = s.firstDay {
                Text((year == nil ? "First visit " : "First in \(String(year!)) ") + AtlasFormat.day(first))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onTapGesture { showList = true }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Picker("Year", selection: $year) {
                    Text("All Years").tag(Int?.none)
                    ForEach(model.file.map(AtlasStats.years) ?? [], id: \.self) { y in
                        Text(String(y)).tag(Int?.some(y))
                    }
                }
                Picker("Map Style", selection: $style) {
                    ForEach(AtlasStyle.allCases, id: \.self) { s in
                        Label(s.title, systemImage: s == .green ? "leaf" : "flag").tag(s)
                    }
                }
            } label: {
                Label("View", systemImage: year == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            Button { showList = true } label: { Label("Places", systemImage: "list.bullet") }
        }
    }

    // MARK: texture

    private var textureKey: String {
        guard let file = model.file, model.outlines != nil else { return "none" }
        return AtlasPaint(file: file, year: year, style: style, dark: scheme == .dark).cacheKey
            + "#\(model.flags.count)"
    }

    private func makeTexture() async {
        guard let file = model.file else { return }
        let paint = AtlasPaint(file: file, year: year, style: style, dark: scheme == .dark)
        if let t = await model.texture(for: paint), !Task.isCancelled { texture = t }
    }

    // MARK: tap

    private func tapped(_ p: AtlasPoint, _ stats: AtlasStats) {
        guard let outlines = model.outlines, let id = outlines.country(at: p) else { return }
        focusToken += 1
        focus = AtlasFocus(point: p, token: focusToken)
        guard stats.countries.contains(where: { $0.id == id }) else {
            show("Not explored yet")
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(850))
            country = AtlasCountryRoute(id: id)
        }
    }

    private func show(_ text: String) {
        withAnimation { note = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { if note == text { note = nil } }
        }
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
}
