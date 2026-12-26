import SwiftUI
import UIKit
import NowfrogCore

/// One country, full screen, in the map style chosen in Atlas ⋯ › Map Style: Apple Maps (the default: Apple's names,
/// roads and zoom, our shapes on top; only the shapes go to MapKit, no coordinate is sent anywhere, no geocoding or
/// search) or the nowfrog map drawn from the shapes. Visited units green, region borders thin. Tap a visited unit for
/// its photos; tap anywhere else to mark the place (unit, region or the whole country) by hand. Scratch mode: the
/// unexplored land is under a silver coating; rub a place with one finger (two move the map), a €2 coin follows it and
/// the coating comes off; past ~60 % the rest clears and the place is marked.
struct AtlasCountryView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("atlas.mapStyle") private var mapStyle: AtlasMapStyle = .standard
    let countryID: String
    let year: Int?
    /// Where to look first (the globe's view when a deep pinch handed over).
    var focus: AtlasBox?
    @State private var unit: AtlasUnitRoute?
    @State private var showList = false
    @State private var content: AtlasFlatContent?
    @State private var scratchMode = false
    @State private var choice: AtlasMarkChoice?
    @State private var packLoaded = false

    private var model: AtlasModel { env.atlas }

    private var country: AtlasCountry? {
        model.file?.country(countryID) ?? model.packs[countryID]?.country ?? model.worldCountry(countryID)
    }

    var body: some View {
        Group {
            if let file = model.file, let country, let outlines = model.outlines {
                let stats = AtlasStats.compute(file, year: year)
                let row = stats.countries.first { $0.id == countryID }
                ZStack(alignment: .top) {
                    if let content {
                        map(content, stats: stats, outlines: outlines)
                            .ignoresSafeArea(edges: .bottom)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    header(country, row)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                .task(id: contentKey(file)) {
                    if !packLoaded {
                        await model.loadPack(countryID)
                        packLoaded = true
                    }
                    content = await AtlasFlatContent.make(countryID: countryID, model: model, file: file, year: year,
                                                          dark: scheme == .dark)
                }
                .navigationTitle(country.name)
            } else {
                ContentUnavailableView("Not Found", systemImage: "globe")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .confirmationDialog(choice?.title ?? "", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                            titleVisibility: .visible, presenting: choice) { c in
            ForEach(c.actions) { a in
                Button(a.label) { perform(a) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { c in
            Text(c.message)
        }
        .navigationDestination(item: $unit) { u in AtlasUnitView(unitID: u.id, year: year) }
        .navigationDestination(isPresented: $showList) { AtlasListView(year: year, countryID: countryID) }
    }

    @ViewBuilder
    private func map(_ content: AtlasFlatContent, stats: AtlasStats, outlines: AtlasOutlines) -> some View {
        switch mapStyle {
        case .apple:
            AtlasAppleMap(content: content, scratchMode: scratchMode, reduceMotion: reduceMotion, focus: focus,
                          onTap: { tapped($0, stats: stats, outlines: outlines) },
                          scratchTarget: { scratchTarget(at: $0, stats: stats) },
                          onScratched: { scratched($0) })
        case .nowfrog:
            AtlasFlatMap(content: content, interactive: true, scratchMode: scratchMode, reduceMotion: reduceMotion,
                         focus: focus,
                         onTap: { tapped($0, stats: stats, outlines: outlines) },
                         scratchTarget: { scratchTarget(at: $0, stats: stats) },
                         onScratched: { scratched($0) })
        }
    }

    private func contentKey(_ file: AtlasFile) -> String {
        "\(scheme == .dark)|\(year ?? 0)|\(file.generated ?? "")|\(model.marks.marks.count)|"
            + "\(model.marks.marks.last?.id ?? "")|\(packLoaded)"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                withAnimation(.snappy) { scratchMode.toggle() }
            } label: {
                Label(scratchMode ? "Done Scratching" : "Scratch", systemImage: scratchMode ? "hand.draw.fill" : "hand.draw")
            }
            .accessibilityHint("Covers the unexplored places; rub one with your finger to scratch it off")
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
                if let c = country {
                    if model.isMarked(countryID) {
                        Button("Unmark \(c.name)", systemImage: "xmark.circle") { model.unmark(countryID) }
                    } else {
                        Button("Mark \(c.name) as Visited", systemImage: "checkmark.circle") {
                            if let m = model.makeMark(id: countryID, level: .country, countryID: countryID) { model.mark(m) }
                        }
                    }
                }
                Button("Places", systemImage: "list.bullet") { showList = true }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
        }
    }

    private func header(_ c: AtlasCountry, _ row: AtlasStats.Country?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if scratchMode {
                Text("Rub the silver coating with one finger").font(.headline)
                Text("Two fingers move and zoom the map").font(.footnote).foregroundStyle(.secondary)
            } else if let row {
                Text("\(row.headline) · \(row.regions) / \(row.totalRegions) \(row.regionLabel)")
                    .font(.headline)
                if let first = row.firstDay, let last = row.lastDay {
                    Text(first == last ? AtlasFormat.day(first) : "\(AtlasFormat.day(first)) – \(AtlasFormat.day(last))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if row.marked || row.photos == 0 {
                    Text("Marked by hand").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text(year.map { "No photos here in \(String($0))" } ?? "Not explored yet").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("Tap Scratch and rub a place, or tap it to mark it").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    // MARK: tap: photos, or mark by hand

    private func tapped(_ p: AtlasPoint, stats: AtlasStats, outlines: AtlasOutlines) {
        let pack = model.outlinesOfPack(countryID)
        let unitID = outlines.unit(at: p) ?? pack?.unit(at: p)
        if let unitID, unitID.hasPrefix(countryID + "."), stats.visitedUnits.contains(unitID),
           model.file?.units.first(where: { $0.id == unitID })?.photos.isEmpty == false {
            unit = AtlasUnitRoute(id: unitID)
            return
        }
        guard model.outlines?.world.first(where: { $0.id == countryID })?.contains(p) ?? true
                || unitID?.hasPrefix(countryID + ".") == true else { return }
        var actions: [AtlasMarkChoice.Action] = []
        var title = country?.name ?? countryID
        var message = "Not explored yet"
        if let unitID, unitID.hasPrefix(countryID + "."), let m = model.makeMark(id: unitID, level: .unit, countryID: countryID) {
            title = m.name
            if model.isMarked(unitID) {
                message = "Marked by hand"
                actions.append(.init(kind: .unmark(unitID), label: "Unmark \(m.name)"))
            } else if stats.visitedUnits.contains(unitID) {
                message = "In your photos"
            } else {
                actions.append(.init(kind: .mark(m), label: "Mark \(m.name) as Visited"))
                actions.append(.init(kind: .scratch, label: "Scratch It Off"))
            }
        }
        if let regionID = pack?.region(at: p) ?? outlines.region(at: p), regionID.hasPrefix(countryID + ".") {
            if model.isMarked(regionID) {
                let name = model.marks.mark(regionID)?.name ?? regionID
                actions.append(.init(kind: .unmark(regionID), label: "Unmark \(name) (whole region)"))
            } else if let m = model.makeMark(id: regionID, level: .region, countryID: countryID) {
                actions.append(.init(kind: .mark(m), label: "Mark \(m.name) (whole region)"))
            }
        }
        if model.isMarked(countryID) {
            actions.append(.init(kind: .unmark(countryID), label: "Unmark \(country?.name ?? countryID) (whole country)"))
        } else if !stats.countries.contains(where: { $0.id == countryID }),
                  let m = model.makeMark(id: countryID, level: .country, countryID: countryID) {
            actions.append(.init(kind: .mark(m), label: "Mark \(m.name) (whole country)"))
        }
        guard !actions.isEmpty else { return }
        choice = AtlasMarkChoice(title: title, message: message, actions: actions)
    }

    private func perform(_ a: AtlasMarkChoice.Action) {
        switch a.kind {
        case .mark(let m): model.mark(m)
        case .unmark(let id): model.unmark(id)
        case .scratch: withAnimation(.snappy) { scratchMode = true }
        }
    }

    // MARK: scratch

    /// What a finger at `p` would scratch: the unexplored unit there (from the country pack), else the whole country
    /// when it is still unexplored and the PC never built its units. Under the coating: the green of one day.
    private func scratchTarget(at p: AtlasPoint, stats: AtlasStats) -> AtlasScratchTarget? {
        let green = AtlasPalette.mapGreen(level: AtlasShade.level(days: 1), dark: scheme == .dark)
        if let pack = model.outlinesOfPack(countryID), !pack.units.isEmpty {
            guard let o = pack.units.first(where: { $0.contains(p) }), !stats.visitedUnits.contains(o.id) else { return nil }
            return AtlasScratchTarget(id: o.id, level: .unit, outline: o, color: green)
        }
        guard !stats.countries.contains(where: { $0.id == countryID }),
              let o = model.outlines?.world.first(where: { $0.id == countryID }), o.contains(p) else { return nil }
        return AtlasScratchTarget(id: countryID, level: .country, outline: o, color: green)
    }

    private func scratched(_ t: AtlasScratchTarget) {
        guard let m = model.makeMark(id: t.id, level: t.level, countryID: countryID, scratched: true) else { return }
        model.mark(m)
    }
}

extension AtlasFlatContent {
    /// The country map's content (both styles): the outlines, the green of each visited unit (always green on the
    /// maps; the Flags style is the globe's), and the names, worked out off the main thread (a pack can have tens of
    /// thousands of units).
    @MainActor
    static func make(countryID: String, model: AtlasModel, file: AtlasFile, year: Int?, dark: Bool) async -> AtlasFlatContent? {
        guard let outlines = model.outlines else { return nil }
        let pack = model.outlinesOfPack(countryID)
        let names = model.regionNames()
        var unitNames = Dictionary((model.packs[countryID]?.units ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for u in file.units where u.c == countryID { unitNames[u.id] = u.name }
        let paint = AtlasPaint(file: file, year: year, style: .green, dark: dark)
        let key = "\(countryID)|\(paint.cacheKey)|\(pack?.units.count ?? -1)|\(names.count)|\(dark)"
        return await Task.detached(priority: .userInitiated) {
            AtlasFlatContent.build(countryID: countryID, outlines: outlines, pack: pack, file: file, year: year,
                                   dark: dark, paint: paint, regionNames: names, unitNames: unitNames, key: key)
        }.value
    }
}

/// The marking actions offered for a tapped place.
struct AtlasMarkChoice: Identifiable {
    struct Action: Identifiable {
        enum Kind {
            case mark(AtlasMark)
            case unmark(String)
            case scratch
        }

        let id = UUID()
        let kind: Kind
        let label: String
    }

    let id = UUID()
    let title: String
    let message: String
    let actions: [Action]
}
