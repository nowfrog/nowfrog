import SwiftUI
import NowfrogCore

/// The sheet of a country tapped on the globe, all inside the app: its flag, first and last visit, the years, the
/// photos, the regions and (Italy) the comuni visited, and a small flat map drawn from the shapes with the visited
/// units filled. "Open Map" shows the full map (marking and Scratch mode).
struct AtlasCountrySheet: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.colorScheme) private var scheme
    @AppStorage("atlas.style") private var style: AtlasStyle = .green
    let countryID: String
    let year: Int?
    let openMap: () -> Void
    @State private var unit: AtlasUnitRoute?
    @State private var content: AtlasFlatContent?
    @State private var allUnits = false
    @State private var allRegions = false

    private var model: AtlasModel { env.atlas }

    var body: some View {
        NavigationStack {
            if let file = model.file {
                let country = file.country(countryID) ?? model.packs[countryID]?.country ?? model.worldCountry(countryID)
                let d = AtlasCountryDetail.make(countryID, file: file, year: year, country: country)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header(d)
                        mapCard(d)
                        if d.visited { numbers(d) } else { unexplored }
                        if !d.years.isEmpty { years(d) }
                        if !d.regions.isEmpty { regions(d) }
                        if !d.visitedUnits.isEmpty { units(d) }
                        actions(d)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
                .navigationDestination(item: $unit) { u in AtlasUnitView(unitID: u.id, year: year) }
                .task(id: contentKey(file)) {
                    await model.loadPack(countryID)
                    if style == .flags, let c = country { await model.loadFlags([c.iso2]) }
                    content = AtlasFlatContent.make(countryID: countryID, model: model,
                                                    paint: AtlasPaint(file: file, year: year, style: style, dark: scheme == .dark))
                }
            } else {
                ProgressView()
            }
        }
    }

    private func contentKey(_ file: AtlasFile) -> String {
        "\(countryID)|\(style.rawValue)|\(scheme == .dark)|\(year ?? 0)|\(file.generated ?? "")|\(model.marks.marks.count)|\(model.flags.count)"
    }

    // MARK: parts

    private func header(_ d: AtlasCountryDetail) -> some View {
        HStack(spacing: 14) {
            Text(d.flag)
                .font(.system(size: 46))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(.title2.weight(.bold))
                Text(status(d)).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func status(_ d: AtlasCountryDetail) -> String {
        if !d.visited { return year.map { "No visit in \(String($0))" } ?? "Not visited yet" }
        if d.marked && d.units == 0 { return "Marked by hand" }
        if let c = AtlasContinent.of(d.id) { return "Visited · \(c.title)" }
        return "Visited"
    }

    private func mapCard(_ d: AtlasCountryDetail) -> some View {
        AtlasFlatMap(content: content, interactive: false, onTap: { p in mapTapped(p, d) })
            .frame(height: 210)
            .clipShape(.rect(cornerRadius: 18))
            .overlay {
                if content == nil { ProgressView() }
            }
            .overlay(alignment: .bottomTrailing) {
                Button("Open Map", systemImage: "arrow.up.left.and.arrow.down.right") { openMap() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .padding(8)
                    .accessibilityLabel("Open the map of \(d.name)")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Map of \(d.name), visited places in green")
    }

    private func mapTapped(_ p: AtlasPoint, _ d: AtlasCountryDetail) {
        let pack = model.outlinesOfPack(countryID)
        if let id = model.outlines?.unit(at: p) ?? pack?.unit(at: p),
           d.visitedUnits.contains(where: { $0.id == id && !$0.photos.isEmpty }) {
            unit = AtlasUnitRoute(id: id)
        } else {
            openMap()
        }
    }

    private func numbers(_ d: AtlasCountryDetail) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            tile("First visit", d.firstDay.map(AtlasFormat.day) ?? "—")
            tile("Last visit", d.lastDay.map(AtlasFormat.day) ?? "—")
            tile("Photos", d.photos.formatted())
            tile("Days", d.days.formatted())
            tile(d.unitLabel.capitalized, "\(d.units.formatted()) / \(d.totalUnits.formatted())")
            tile(d.regionLabel.capitalized, "\(d.regions.count.formatted()) / \(max(d.totalRegions, d.regions.count).formatted())")
        }
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.footnote).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private var unexplored: some View {
        Text("Tap Open Map to mark a place you have been, or scratch it off.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }

    private func years(_ d: AtlasCountryDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Years").font(.headline)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(d.years, id: \.self) { y in
                        Text(String(y))
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.18), in: .capsule)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func regions(_ d: AtlasCountryDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(d.regionLabel.capitalized).font(.headline)
                Spacer()
                Text(d.regionsHeadline).font(.subheadline).foregroundStyle(.secondary)
            }
            let list = allRegions ? d.regions : Array(d.regions.prefix(6))
            ForEach(list) { r in
                HStack {
                    Text(r.name)
                    Spacer()
                    Text(r.marked && r.units == 0 ? "marked" : "\(r.units.formatted()) \(r.units == 1 ? AtlasLabels.singular(d.unitLabel) : d.unitLabel)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
            if d.regions.count > 6 {
                Button(allRegions ? "Show Fewer" : "Show All \(d.regions.count)") { withAnimation { allRegions.toggle() } }
                    .font(.subheadline)
            }
        }
    }

    private func units(_ d: AtlasCountryDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(d.unitLabel.capitalized).font(.headline)
                Spacer()
                Text(d.unitsHeadline).font(.subheadline).foregroundStyle(.secondary)
            }
            let list = allUnits ? d.visitedUnits : Array(d.visitedUnits.prefix(8))
            ForEach(list) { u in
                Button {
                    if !u.photos.isEmpty { unit = AtlasUnitRoute(id: u.id) }
                } label: {
                    HStack(spacing: 10) {
                        let c = AtlasPalette.green(level: AtlasShade.level(days: u.days(in: year).count, photos: u.photos.count,
                                                                           manual: u.manual), dark: scheme == .dark)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(red: c.r, green: c.g, blue: c.b))
                            .frame(width: 12, height: 12)
                        Text(u.name)
                        Spacer()
                        if u.manual && u.photos.isEmpty {
                            Image(systemName: "hand.draw").font(.footnote).foregroundStyle(.secondary)
                                .accessibilityLabel("Marked by hand")
                        } else {
                            Text(AtlasFormat.days(max(u.days(in: year).count, 1))).font(.footnote).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.vertical, 2)
            }
            if d.visitedUnits.count > 8 {
                Button(allUnits ? "Show Fewer" : "Show All \(d.visitedUnits.count.formatted())") {
                    withAnimation { allUnits.toggle() }
                }
                .font(.subheadline)
            }
        }
    }

    private func actions(_ d: AtlasCountryDetail) -> some View {
        VStack(spacing: 10) {
            Button { openMap() } label: {
                Label("Open Map", systemImage: "map").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            if model.isMarked(countryID) {
                Button(role: .destructive) { model.unmark(countryID) } label: {
                    Label("Unmark \(d.name)", systemImage: "xmark.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            } else if !d.visited {
                Button {
                    if let m = model.makeMark(id: countryID, level: .country, countryID: countryID) { model.mark(m) }
                } label: {
                    Label("Mark \(d.name) as Visited", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
            }
        }
        .padding(.top, 4)
    }
}
