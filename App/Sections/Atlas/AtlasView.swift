import SwiftUI
import UIKit
import NowfrogCore

/// Library › Atlas: a globe of the places Andrea's photos were taken in or he marked by hand (green, deeper with more
/// days; or flags) under a grey scratch-off coating, with the counters on a glass panel. New places since the last look
/// are scratched off automatically by a coin; tap a country to fly there and open its map (where Scratch mode is).
struct AtlasView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("atlas.style") private var style: AtlasStyle = .green
    @State private var year: Int?
    @State private var texture: UIImage?
    @State private var focus: AtlasFocus?
    @State private var focusToken = 0
    @State private var country: AtlasCountryRoute?
    @State private var showList = false
    @State private var note: String?
    @State private var sheen: UIImage?
    @State private var handle = AtlasGlobeHandle()
    @State private var overlay = AtlasOverlayHolder()
    @State private var director: AtlasRevealDirector?
    @State private var revealChecked = false
    @State private var summary: String?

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
        if let file = model.file, !file.units.isEmpty || !file.markedCountries.isEmpty || !file.markedRegions.isEmpty {
            let stats = AtlasStats.compute(file, year: year)
            ZStack(alignment: .bottom) {
                Color(.systemGroupedBackground).ignoresSafeArea()
                AtlasGlobe(texture: texture, sheen: sheen, focus: focus, dark: scheme == .dark, handle: handle) {
                    tapped($0, stats)
                }
                .ignoresSafeArea(edges: .bottom)
                .overlay {
                    if texture == nil { ProgressView() }
                }
                .accessibilityLabel("Globe of the places in your photos")
                .accessibilityHint("Drag to turn, pinch to zoom, tap a country to open it")
                AtlasRevealOverlay(holder: overlay)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                if director != nil {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { director?.skip() }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Skip the reveal")
                    Text("Tap to skip")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 24)
                        .allowsHitTesting(false)
                } else {
                    panel(stats)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
                if let summary {
                    VStack(spacing: 4) {
                        Text("New on your map").font(.footnote).foregroundStyle(.secondary)
                        Text(summary).font(.title3.weight(.semibold))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityElement(children: .combine)
                }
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
        guard let t = await model.texture(for: paint), !Task.isCancelled else { return }
        texture = t
        sheen = await model.sheen(for: paint)
        await revealIfNew(after: paint, afterTexture: t)
    }

    // MARK: reveal (gratta e vinci)

    /// Places visited since the last look are scratched off once, when Atlas opens (every year's view only).
    private func revealIfNew(after: AtlasPaint, afterTexture: UIImage) async {
        guard !revealChecked, year == nil, director == nil else { return }
        revealChecked = true
        guard let plan = model.revealPlan(), let before = model.fileBefore(plan), let outlines = model.outlines else { return }
        let beforePaint = AtlasPaint(file: before, year: nil, style: after.style, dark: after.dark)
        guard let beforeTexture = await model.texture(for: beforePaint), !Task.isCancelled else { return }
        let d = AtlasRevealDirector(handle: handle, overlay: overlay)
        d.onFinish = { text in
            model.markRevealed()
            withAnimation(.snappy) {
                director = nil
                summary = text.isEmpty ? nil : text
            }
            Task {
                try? await Task.sleep(for: .seconds(3))
                withAnimation { if summary == text { summary = nil } }
            }
        }
        director = d
        let flags = model.flags.compactMapValues { img in img.cgImage.map { AtlasImage(cg: $0) } }
        let inputs = AtlasRevealDirector.Inputs(plan: plan, before: beforePaint, after: after, outlines: outlines,
                                                flags: flags, beforeTexture: beforeTexture, afterTexture: afterTexture,
                                                reduceMotion: reduceMotion)
        // not tied to the texture task: a new texture (flags loaded) must not cut the reveal short
        Task { await d.play(inputs) }
    }

    // MARK: tap

    private func tapped(_ p: AtlasPoint, _ stats: AtlasStats) {
        guard let outlines = model.outlines, let id = outlines.country(at: p) else { return }
        focusToken += 1
        focus = AtlasFocus(point: p, token: focusToken)
        if !stats.countries.contains(where: { $0.id == id }) {
            // still under the coating: its map is where it can be scratched off or marked
            show("Not explored yet: scratch it off on its map")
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
