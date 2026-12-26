import SwiftUI
import UIKit
import NowfrogCore

/// Life › Atlas: one continuous map of the whole world (Apple Maps: MapKit's own 3D globe far out, street level close
/// in) with the places of Andrea's photos and the ones he marked by hand on top, at the detail the zoom shows: visited
/// countries tinted far out, then the visited comuni, counties and Kreise in green. Pinch anywhere: no screen per
/// country. The header gives the world's totals, or the country under the centre once zoomed in on it; a tap on a
/// place shows a small card over the map. Places found since the last look are scratched off one at a time on the same
/// map when Atlas opens. Private: never in Today, widgets, Siri, Spotlight or search; MapKit only renders our shapes
/// (no geocoding, no search).
struct AtlasView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var map = AtlasMapHandle()
    @State private var year: Int?
    @State private var scratchMode = false
    @State private var paint: AtlasWorldPaint?
    @State private var stats: AtlasStats?
    /// The country under the centre, once zoomed in on it (nil: the world).
    @State private var centreCountry: String?
    @State private var span = 360.0
    @State private var selection: AtlasPlaceInfo?
    @State private var selectedPoint: AtlasPoint?
    @State private var showStats = false
    @State private var showList = false
    @State private var listCountry: String?
    @State private var unit: AtlasUnitRoute?
    @State private var director: AtlasRevealDirector?
    @State private var revealChecked = false
    @State private var summary: String?

    private var model: AtlasModel { env.atlas }
    private var dark: Bool { scheme == .dark }

    var body: some View {
        content
            .navigationTitle("Atlas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar { toolbar }
            .navigationDestination(isPresented: $showStats) {
                AtlasStatsView(year: year) { id in
                    showStats = false
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        await focus(country: id)
                    }
                }
            }
            .navigationDestination(isPresented: $showList) { AtlasListView(year: year, countryID: listCountry) }
            .navigationDestination(item: $unit) { u in AtlasUnitView(unitID: u.id, year: year) }
            .task { model.start() }
            .onChange(of: paintKey, initial: true) { updatePaint() }
            .task(id: revealKey) { startRevealIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            if let outlines = model.outlines, model.file != nil {
                AtlasWorldMapRepresentable(handle: map, outlines: outlines, packs: model.packOutlinesByCountry,
                                           geometryKey: geometryKey, paint: director?.paint ?? paint,
                                           scratchMode: scratchMode && director == nil, reduceMotion: reduceMotion,
                                           onTap: { tapped($0) },
                                           onMoved: { moved($0, $1) },
                                           scratchTarget: { scratchTarget(at: $0) },
                                           onScratched: { scratched($0) })
                    .ignoresSafeArea()
                    .accessibilityLabel("Map of the places in your photos")
                    .accessibilityHint("Pinch to zoom anywhere, tap a place for its card")
                overlays
                    .environment(\.colorScheme, .dark)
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
    }

    private var overlays: some View {
        VStack(spacing: 10) {
            if let header = headerContent {
                Button { showStats = true } label: { AtlasHeader(content: header) }
                    .buttonStyle(.plain)
                    .disabled(director != nil)
            }
            if scratchMode, director == nil {
                Text("Rub the silver coating with one finger · two fingers move the map")
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .atlasCapsule()
                    .transition(.opacity)
            }
            if let summary { banner(summary) }
            Spacer(minLength: 0)
            if let director {
                revealCard(director)
            } else if let selection {
                AtlasPlaceCard(info: selection, onAction: perform, onClose: { withAnimation(.snappy) { self.selection = nil } })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .animation(reduceMotion ? nil : .snappy, value: selection)
        .animation(reduceMotion ? nil : .snappy, value: scratchMode)
    }

    // MARK: header

    private var headerContent: AtlasHeader.Content? {
        guard let file = model.file, let stats else { return nil }
        if let id = centreCountry {
            let flag = AtlasCountryDetail.flagEmoji(file.country(id)?.iso2 ?? model.worldCountry(id)?.iso2 ?? "")
            let name = file.country(id)?.name ?? model.worldCountry(id)?.name ?? id
            if let row = stats.countries.first(where: { $0.id == id }) {
                let headline = row.marked && row.units == 0 ? "Marked by hand"
                    : "\(row.headline) · \(row.regions.formatted()) / \(row.totalRegions.formatted()) \(row.regionLabel)"
                let dates = row.firstDay.flatMap { f in row.lastDay.map { AtlasFormat.span(f, $0) } }
                return .country(flag: flag, name: name, headline: headline, dates: dates)
            }
            return .unexplored(flag: flag, name: name,
                               note: year.map { "No photos here in \(String($0))" } ?? "Not explored yet")
        }
        let w = AtlasWorldStats.compute(stats)
        return .world(countries: w.countries, share: w.sharePercent, continents: w.continents.count, regions: w.regions,
                      places: w.places)
    }

    // MARK: cards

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
                    .buttonStyle(.bordered)
                    .accessibilityHint("Clears this place without scratching")
                Button("Reveal All") { d.revealAll() }
                    .buttonStyle(.bordered)
                Spacer()
            }
            .tint(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .atlasCard(cornerRadius: 24)
    }

    private func banner(_ text: String) -> some View {
        VStack(spacing: 4) {
            Text("New on your map").font(.footnote).foregroundStyle(.secondary)
            Text(text).font(.title3.weight(.semibold))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .atlasCard(cornerRadius: 22)
        .transition(.move(edge: .top).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }

    // MARK: toolbar

    /// One capsule of our own dark frosted panel (Liquid Glass picked up the map and the globe behind it: a green and
    /// blue smear across the capsule).
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 20) {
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
                .disabled(director != nil)
                Button {
                    withAnimation(.snappy) {
                        scratchMode.toggle()
                        selection = nil
                    }
                } label: {
                    Label(scratchMode ? "Done Scratching" : "Scratch", systemImage: scratchMode ? "hand.draw.fill" : "hand.draw")
                }
                .disabled(director != nil)
                .accessibilityHint("Covers the unexplored places; rub one with your finger to scratch it off")
                Menu {
                    Button("Back to Italy", systemImage: "house") { map.view?.goHome() }
                    Button("Numbers", systemImage: "chart.bar") { showStats = true }
                    Button("Places", systemImage: "list.bullet") {
                        listCountry = nil
                        showList = true
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .disabled(director != nil)
            }
            .labelStyle(.iconOnly)
            .font(.body.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(height: 40)
            .atlasCapsule()
            .environment(\.colorScheme, .dark)
        }
        .sharedBackgroundVisibility(.hidden)
    }

    // MARK: paint and shapes

    private var paintKey: String {
        guard let file = model.file else { return "none" }
        return "\(file.generated ?? "")|\(file.units.count)|\(year ?? 0)|\(dark)|\(model.marks.marks.count)|"
            + "\(model.marks.marks.last?.id ?? "")|\(file.markedCountries.count)|\(file.markedRegions.count)"
    }

    private func updatePaint() {
        guard let file = model.file else { return }
        stats = AtlasStats.compute(file, year: year)
        paint = AtlasWorldPaint(file: file, year: year, dark: dark)
        if let p = selectedPoint, selection != nil { tapped(p) }
    }

    private var geometryKey: String {
        let o = model.outlines
        // `packs` is observed (the outlines of a pack are not): a pack loaded redraws the map with its units
        return "\(model.file?.generated ?? "")|\(o?.world.count ?? 0)|\(o?.regions.count ?? 0)|\(o?.units.count ?? 0)|"
            + model.packs.keys.sorted().joined(separator: ",")
    }

    // MARK: moving

    private func moved(_ centre: AtlasPoint, _ longitudes: Double) {
        span = longitudes
        let id = AtlasWorldMap.showsCountry(visibleLongitudes: longitudes)
            ? model.countryIndex?.country(at: centre)?.id : nil
        if id != centreCountry {
            withAnimation(reduceMotion ? nil : .snappy) { centreCountry = id }
        }
        // the country's every unit, before they are big enough to scratch or tap
        if let id, AtlasWorldMap.wantsPack(visibleLongitudes: longitudes) {
            Task { await model.loadPackOnce(id) }
        }
    }

    /// The map on a country, its card up (from Numbers).
    private func focus(country id: String) async {
        guard let o = model.outlines?.world.first(where: { $0.id == id }) else { return }
        await map.view?.fly(to: o.mainBox)
        showCountry(id)
    }

    // MARK: tap: the card of a place

    private func tapped(_ p: AtlasPoint) {
        guard director == nil, let file = model.file, let stats else { return }
        guard let countryID = model.countryIndex?.country(at: p)?.id ?? model.outlines?.country(at: p) else {
            withAnimation(.snappy) { selection = nil }
            return
        }
        selectedPoint = p
        UISelectionFeedbackGenerator().selectionChanged()
        // zoomed in, the unit under the finger; far out, the country
        if AtlasWorldMap.showsCountry(visibleLongitudes: span) {
            let pack = model.outlinesOfPack(countryID)
            let unitID = [model.outlines?.unit(at: p), pack?.unit(at: p)].compactMap { $0 }
                .first { $0.hasPrefix(countryID + ".") }
            if let unitID, let info = unitInfo(unitID, countryID: countryID, point: p, file: file, stats: stats) {
                selection = info
                return
            }
        }
        showCountry(countryID)
    }

    private func showCountry(_ id: String) {
        guard let file = model.file else { return }
        let country = file.country(id) ?? model.packs[id]?.country ?? model.worldCountry(id)
        let d = AtlasCountryDetail.make(id, file: file, year: year, country: country)
        var actions: [AtlasPlaceInfo.Action] = []
        if d.visited { actions.append(.init(kind: .places(id), label: "Places", systemImage: "list.bullet")) }
        if model.isMarked(id) {
            actions.append(.init(kind: .unmark(id), label: "Unmark", systemImage: "xmark.circle"))
        } else if !d.visited {
            actions.append(.init(kind: .mark(id: id, level: .country, country: id), label: "Mark as Visited",
                                 systemImage: "checkmark.circle"))
            actions.append(.init(kind: .scratch, label: "Scratch", systemImage: "hand.draw"))
        }
        let status: String
        if !d.visited {
            status = year.map { "No visit in \(String($0))" } ?? "Not visited yet"
        } else if d.marked && d.units == 0 {
            status = "Marked by hand"
        } else {
            status = AtlasContinent.of(d.id).map { "Visited · \($0.title)" } ?? "Visited"
        }
        withAnimation(.snappy) {
            selection = AtlasPlaceInfo(flag: d.flag, title: d.name, subtitle: status,
                                       headline: d.visited && d.units > 0 ? "\(d.unitsHeadline) · \(d.regionsHeadline)" : nil,
                                       firstDay: d.firstDay, lastDay: d.lastDay, photos: d.photos, days: d.days,
                                       actions: actions)
        }
    }

    private func unitInfo(_ unitID: String, countryID: String, point p: AtlasPoint, file: AtlasFile,
                          stats: AtlasStats) -> AtlasPlaceInfo? {
        let country = file.country(countryID) ?? model.packs[countryID]?.country ?? model.worldCountry(countryID)
        let flag = AtlasCountryDetail.flagEmoji(country?.iso2 ?? "")
        let countryName = country?.name ?? countryID
        let pack = model.outlinesOfPack(countryID)
        let regionID = pack?.region(at: p) ?? model.outlines?.region(at: p)
        let regionName = regionID.flatMap { r in model.packs[countryID]?.regions.first { $0.id == r }?.name ?? file.region(r)?.name }
        let where_ = [regionName, countryName].compactMap { $0 }.joined(separator: " · ")
        var actions: [AtlasPlaceInfo.Action] = []
        if stats.visitedUnits.contains(unitID), let u = file.units.first(where: { $0.id == unitID }) {
            let days = u.days(in: year).sorted()
            if !u.photos.isEmpty { actions.append(.init(kind: .photos(unitID), label: "Photos", systemImage: "photo.on.rectangle")) }
            if model.isMarked(unitID) { actions.append(.init(kind: .unmark(unitID), label: "Unmark", systemImage: "xmark.circle")) }
            return AtlasPlaceInfo(flag: flag, title: u.name, subtitle: where_, firstDay: days.first, lastDay: days.last,
                                  photos: u.photos.count, days: max(days.count, u.manual ? 1 : 0), actions: actions)
        }
        let name = model.packs[countryID]?.units.first { $0.id == unitID }?.name
            ?? file.units.first { $0.id == unitID }?.name ?? unitID
        actions.append(.init(kind: .mark(id: unitID, level: .unit, country: countryID), label: "Mark as Visited",
                             systemImage: "checkmark.circle"))
        actions.append(.init(kind: .scratch, label: "Scratch", systemImage: "hand.draw"))
        if let regionID, regionID.hasPrefix(countryID + ".") {
            if model.isMarked(regionID) {
                actions.append(.init(kind: .unmark(regionID), label: "Unmark \(regionName ?? "Region")", systemImage: "xmark.circle"))
            } else {
                actions.append(.init(kind: .mark(id: regionID, level: .region, country: countryID),
                                     label: "Mark \(regionName ?? "Region")", systemImage: "checkmark.circle.badge.plus"))
            }
        }
        return AtlasPlaceInfo(flag: flag, title: name, subtitle: "Not explored yet · \(where_)", actions: actions)
    }

    private func perform(_ a: AtlasPlaceInfo.Action) {
        switch a.kind {
        case .photos(let id):
            unit = AtlasUnitRoute(id: id)
        case .places(let id):
            listCountry = id
            showList = true
        case let .mark(id, level, country):
            if let m = model.makeMark(id: id, level: level, countryID: country) { model.mark(m) }
        case .unmark(let id):
            model.unmark(id)
        case .scratch:
            withAnimation(.snappy) {
                selection = nil
                scratchMode = true
            }
        }
    }

    // MARK: scratch

    /// What a finger at `p` would scratch: the unexplored unit there (from the country pack), else the whole country
    /// when it is still unexplored and the PC never built its units. Under the coating: the green of one day.
    private func scratchTarget(at p: AtlasPoint) -> AtlasScratchTarget? {
        guard let stats, let countryID = model.countryIndex?.country(at: p)?.id else { return nil }
        let green = AtlasPalette.mapGreen(level: AtlasShade.level(days: 1), dark: dark)
        if let pack = model.outlinesOfPack(countryID), !pack.units.isEmpty {
            guard let o = pack.units.first(where: { $0.contains(p) }), !stats.visitedUnits.contains(o.id) else { return nil }
            return AtlasScratchTarget(id: o.id, level: .unit, outline: o, color: green)
        }
        guard !stats.countries.contains(where: { $0.id == countryID }), !model.isMarked(countryID),
              let o = model.outlines?.world.first(where: { $0.id == countryID }), o.contains(p) else { return nil }
        // the landmass under the finger and what lies near it (not a territory on the other side of the world)
        let ring = o.rings.first { $0.count >= 3 && AtlasPolygon.ringContains($0, p) }
        let near = ring.map { r -> AtlasBox in
            let lons = r.map(\.lon), lats = r.map(\.lat)
            return AtlasBox(west: lons.min() ?? p.lon, south: lats.min() ?? p.lat, east: lons.max() ?? p.lon,
                            north: lats.max() ?? p.lat)
        } ?? o.mainBox
        let outline = AtlasOutline(id: o.id, box: near, rings: o.rings(near: near, degrees: 2), name: o.name)
        return AtlasScratchTarget(id: countryID, level: .country, outline: outline, color: green)
    }

    private func scratched(_ t: AtlasScratchTarget) {
        guard let m = model.makeMark(id: t.id, level: t.level, countryID: String(t.id.prefix(3)), scratched: true) else { return }
        model.mark(m)
    }

    // MARK: the reveal

    private var revealKey: String {
        "\(model.readyForReveal)|\(model.file != nil)|\(model.outlines != nil)|\(year == nil)"
    }

    private func startRevealIfNeeded() {
        guard !revealChecked, year == nil, director == nil, model.readyForReveal, let file = model.file,
              let outlines = model.outlines else { return }
        revealChecked = true
        guard let plan = model.revealPlan() else { return }
        let d = AtlasRevealDirector(map: map, model: model)
        d.prepare(AtlasRevealDirector.Inputs(plan: plan, file: file, outlines: outlines, dark: dark,
                                             reduceMotion: reduceMotion))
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
        selection = nil
        scratchMode = false
        director = d
        Task {
            // the map view is made with the first frame
            for _ in 0..<40 where map.view == nil { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .milliseconds(600))
            await d.play()
        }
    }
}
