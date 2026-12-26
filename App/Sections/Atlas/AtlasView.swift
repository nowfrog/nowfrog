import SwiftUI
import UIKit
import NowfrogCore

/// Life › Atlas: a globe in a starry sky with the places of Andrea's photos (and the ones he marked by hand), in the
/// style of "Terrae": blue sea, grey land, visited countries in the accent green. Drag to turn (north stays up), pinch
/// to zoom (sharp borders and names past a threshold), double tap to come home to Italy, tap a country for its sheet.
/// The card at the bottom is the world only; "replay" colours the globe year by year. Places found since the last look
/// are scratched off one at a time when Atlas opens. Private: never in Today, widgets, Siri, Spotlight or search.
struct AtlasView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @AppStorage("atlas.style") private var style: AtlasStyle = .green
    @AppStorage("atlas.mapStyle") private var mapStyle: AtlasMapStyle = .standard
    @State private var year: Int?
    @State private var texture: UIImage?
    @State private var globe = AtlasGlobeController()
    @State private var sheet: AtlasCountryRoute?
    @State private var countryMap: AtlasCountryRoute?
    /// Where the globe was looking when a deep pinch handed over to the flat map.
    @State private var mapFocus: AtlasBox?
    @State private var showStats = false
    @State private var showList = false
    @State private var director: AtlasRevealDirector?
    @State private var revealChecked = false
    @State private var summary: String?
    @State private var replayTask: Task<Void, Never>?
    @State private var replayYear: Int?
    @State private var replayCountries = 0
    @State private var replaying = false

    private var model: AtlasModel { env.atlas }
    private var dark: Bool { scheme == .dark }

    var body: some View {
        content
            .navigationTitle("Atlas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { toolbar }
            .navigationDestination(item: $countryMap) { r in AtlasCountryView(countryID: r.id, year: year, focus: mapFocus) }
            .navigationDestination(isPresented: $showStats) { AtlasStatsView(year: year) }
            .navigationDestination(isPresented: $showList) { AtlasListView(year: year) }
            .sheet(item: $sheet) { r in
                AtlasCountrySheet(countryID: r.id, year: year) {
                    sheet = nil
                    Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        mapFocus = nil
                        countryMap = r
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .presentationDragIndicator(.visible)
            }
            .task {
                // the globe as it was last time, at once: never an empty globe while the files load
                if texture == nil, let last = await model.lastTexture(dark: dark), texture == nil { texture = last }
                model.start()
            }
            .task(id: textureKey) { await makeTexture() }
            .onAppear { wire() }
            .onDisappear { stopReplay() }
    }

    @ViewBuilder
    private var content: some View {
        ZStack(alignment: .bottom) {
            AtlasStarfield(controller: globe, reduceMotion: reduceMotion)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            if hasPlaces || (texture != nil && model.file == nil) {
                GeometryReader { geo in
                    AtlasGlobe(controller: globe, texture: texture, dark: dark)
                        // with the sheet up the globe moves into the part still visible
                        .offset(y: sheet != nil ? -geo.size.height * 0.22 : 0)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: sheet != nil)
                }
                .ignoresSafeArea()
                .accessibilityLabel("Globe of the places in your photos")
                .accessibilityHint("Drag to turn, pinch to zoom, double tap to come back to Italy, tap a country to open it")
                if texture == nil { ProgressView().tint(.white).frame(maxHeight: .infinity) }
                if let file = model.file {
                    bottom(file)
                        .environment(\.colorScheme, .dark)
                }
                if let summary {
                    banner(summary)
                        .environment(\.colorScheme, .dark)
                }
            } else if model.loading || !model.loadedOnce {
                ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Places Yet", systemImage: "globe.europe.africa")
                } description: {
                    Text(model.error ?? "Places appear here once the PC script has run on photos that have a location.")
                }
                .environment(\.colorScheme, .dark)
            }
        }
    }

    private var hasPlaces: Bool {
        guard let file = model.file else { return false }
        return !file.units.isEmpty || !file.markedCountries.isEmpty || !file.markedRegions.isEmpty
    }

    @ViewBuilder
    private func bottom(_ file: AtlasFile) -> some View {
        if let director {
            revealCard(director)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        } else if replaying {
            replayCard
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        } else if sheet == nil {
            worldCard(AtlasWorldStats.compute(AtlasStats.compute(file, year: year)))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: cards

    /// The world only (Andrea: no Italian numbers here): countries and their share, continents, regions, places, the
    /// first visit. Tap for every number.
    private func worldCard(_ w: AtlasWorldStats) -> some View {
        Button { showStats = true } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(w.countries.formatted())
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(w.countries == 1 ? "country" : "countries").font(.headline)
                        Text("\(w.sharePercent) of the world").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                HStack(spacing: 8) {
                    chip("\(w.continents.count) / \(AtlasContinent.total)", "continents")
                    chip(w.regions.formatted(), w.regions == 1 ? "region" : "regions")
                    chip(w.places.formatted(), w.places == 1 ? "place" : "places")
                }
                if let first = w.firstDay {
                    Text((year.map { "First in \(String($0)): " } ?? "First visit ") + AtlasFormat.day(first))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .atlasCard(cornerRadius: 24)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows every number")
    }

    private func chip(_ value: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(value).font(.subheadline.weight(.semibold)).contentTransition(.numericText())
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.white.opacity(0.08), in: .capsule)
    }

    private func revealCard(_ d: AtlasRevealDirector) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New place \(d.number) of \(d.total)").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "hand.draw").foregroundStyle(.secondary)
            }
            Text(d.title).font(.title2.weight(.bold))
            Text(d.scratching ? "\(d.subtitle) · scratch it off with your finger" : d.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Reveal") { d.revealCurrent() }
                    .buttonStyle(.glass)
                    .accessibilityHint("Clears this place without scratching")
                Button("Reveal All") { d.revealAll() }
                    .buttonStyle(.glass)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .atlasCard(cornerRadius: 24)
    }

    private var replayCard: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(replayYear.map { String($0) } ?? "…")
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 2) {
                Text("\(replayCountries) \(replayCountries == 1 ? "country" : "countries")")
                    .font(.headline)
                    .contentTransition(.numericText())
                Text("Year by year").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button { stopReplay() } label: { Image(systemName: "stop.fill") }
                .buttonStyle(.glass)
                .accessibilityLabel("Stop the replay")
        }
        .padding(16)
        .atlasCard(cornerRadius: 24)
        .accessibilityElement(children: .combine)
    }

    private func banner(_ text: String) -> some View {
        VStack(spacing: 4) {
            Text("New on your map").font(.footnote).foregroundStyle(.secondary)
            Text(text).font(.title3.weight(.semibold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .atlasCard(cornerRadius: 22)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 12)
        .transition(.move(edge: .top).combined(with: .opacity))
        .accessibilityElement(children: .combine)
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
            } label: {
                Label(year.map { String($0) } ?? "All Years", systemImage: year == nil ? "calendar" : "calendar.circle.fill")
            }
            .disabled(director != nil || replaying)
            Button { replaying ? stopReplay() : replay() } label: {
                Label(replaying ? "Stop Replay" : "Replay Years", systemImage: replaying ? "stop.circle" : "play.circle")
            }
            .disabled(director != nil || (model.file.map(AtlasStats.years) ?? []).isEmpty)
            Menu {
                Picker(selection: $mapStyle) {
                    ForEach(AtlasMapStyle.allCases, id: \.self) { s in
                        Label(s.title, systemImage: s == .apple ? "map" : "leaf.circle").tag(s)
                    }
                } label: {
                    Label("Map Style", systemImage: "map")
                    Text(mapStyle.title)
                }
                .pickerStyle(.menu)
                Picker(selection: $style) {
                    ForEach(AtlasStyle.allCases, id: \.self) { s in
                        Label(s.title, systemImage: s == .green ? "leaf" : "flag").tag(s)
                    }
                } label: {
                    Label("Globe Colours", systemImage: "paintpalette")
                    Text(style.title)
                }
                .pickerStyle(.menu)
                Button("Back to Italy", systemImage: "house") { globe.goHome() }
                Button("Numbers", systemImage: "chart.bar") { showStats = true }
                Button("Places", systemImage: "list.bullet") { showList = true }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .disabled(director != nil)
        }
    }

    // MARK: globe

    private func wire() {
        globe.onTap = { p in tapped(p) }
        globe.onSettled = nil
        globe.onDeepZoom = { p, box in deepZoom(p, box) }
    }

    private var textureKey: String {
        guard let file = model.file, model.outlines != nil else { return "none" }
        return AtlasPaint(file: file, year: year, style: style, dark: dark).cacheKey + "#\(model.flags.count)"
    }

    private func makeTexture() async {
        guard let file = model.file, let outlines = model.outlines else { return }
        let paint = AtlasPaint(file: file, year: year, style: style, dark: dark)
        if !revealChecked, year == nil, director == nil, model.readyForReveal {
            revealChecked = true
            if let plan = model.revealPlan() {
                let d = AtlasRevealDirector(globe: globe, model: model)
                director = d
                let final = await model.texture(for: paint)
                await d.prepare(AtlasRevealDirector.Inputs(plan: plan, file: file, style: style, dark: dark, outlines: outlines,
                                                           reduceMotion: reduceMotion, finalTexture: final,
                                                           screenScale: Double(displayScale)))
                texture = final
                d.onFinish = { text in
                    withAnimation(.snappy) {
                        director = nil
                        summary = text.isEmpty ? nil : text
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(3))
                        withAnimation { if summary == text { summary = nil } }
                    }
                }
                // not tied to the texture task: a new texture (flags loaded) must not cut the reveal short
                Task { await d.play() }
                return
            }
        }
        guard let t = await model.texture(for: paint), !Task.isCancelled else { return }
        texture = t
    }

    /// A pinch past the globe's closest zoom: the flat map (in the chosen style) of the country under the centre,
    /// showing about what the fingers asked for. Over the sea the globe just stops.
    private func deepZoom(_ p: AtlasPoint, _ box: AtlasBox) {
        guard director == nil, !replaying else { return }
        guard let id = model.countryIndex?.country(at: p)?.id ?? model.outlines?.country(at: p) else { return }
        sheet = nil
        mapFocus = box
        countryMap = AtlasCountryRoute(id: id)
    }

    // MARK: tap

    private func tapped(_ p: AtlasPoint) {
        guard director == nil else { return }
        let id = model.countryIndex?.country(at: p)?.id ?? model.outlines?.country(at: p)
        guard let id, let o = model.outlines?.world.first(where: { $0.id == id }) else {
            withAnimation { sheet = nil }
            return
        }
        // centre and zoom on the country, then its sheet (everything stays in the app)
        let box = o.mainBox
        globe.fly(to: globe.framing(box, fill: 0.5), duration: reduceMotion ? 0 : 0.9)
        UISelectionFeedbackGenerator().selectionChanged()
        sheet = AtlasCountryRoute(id: id)
    }

    // MARK: replay

    /// The globe coloured year by year, from the year of the first visit to now (cumulative).
    private func replay() {
        guard let file = model.file else { return }
        let years = AtlasReplay.years(file, now: Calendar.current.component(.year, from: Date()))
        guard !years.isEmpty else { return }
        sheet = nil
        let style = self.style, dark = self.dark, model = self.model
        func frame(_ y: Int) -> Task<UIImage?, Never> {
            Task {
                await model.texture(for: AtlasPaint(file: file.through(year: y), year: nil, style: style, dark: dark),
                                    persist: false, width: 2048, height: 1024)
            }
        }
        replaying = true
        replayYear = nil
        globe.holdsTexture = true
        globe.hideDetail()
        var c = globe.camera
        c.distance = max(c.distance, c.wholeGlobeDistance())
        globe.fly(to: c, duration: reduceMotion ? 0 : 0.8)
        replayTask = Task {
            var next: Task<UIImage?, Never>? = frame(years[0])
            for (i, y) in years.enumerated() {
                guard let img = await next?.value, !Task.isCancelled else { break }
                next = i + 1 < years.count ? frame(years[i + 1]) : nil
                globe.set(texture: img, crossfade: !reduceMotion)
                withAnimation(.snappy) {
                    replayYear = y
                    replayCountries = AtlasStats.compute(file.through(year: y)).countries.count
                }
                try? await Task.sleep(for: .milliseconds(reduceMotion ? 1500 : 1100))
            }
            if !Task.isCancelled { stopReplay() }
        }
    }

    private func stopReplay() {
        replayTask?.cancel()
        replayTask = nil
        guard replaying else { return }
        withAnimation { replaying = false }
        globe.holdsTexture = false
        globe.set(texture: texture, crossfade: !reduceMotion)
    }
}

extension View {
    /// The cards over the globe and the starry sky: a dark frosted panel (v2's glass lensed the stars and the Milky Way
    /// into blotches).
    func atlasCard(cornerRadius r: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(Color(red: 0.05, green: 0.07, blue: 0.12).opacity(0.62))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: r, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                }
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

    /// "1,240 km".
    static func km(_ v: Double) -> String { "\(Int(v.rounded()).formatted()) km" }
}
