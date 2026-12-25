import SwiftUI
import NowfrogCore

/// The photos taken in one unit (a comune), from the Photos cache; tapping one opens the Photos viewer.
struct AtlasUnitView: View {
    @Environment(AppEnvironment.self) private var env
    let unitID: String
    let year: Int?
    @State private var selecting = false
    @State private var selection: Set<String> = []

    var body: some View {
        let unit = env.atlas.file?.units.first { $0.id == unitID }
        let list = indices(unit)
        Group {
            if list.isEmpty, unit?.manual == true, unit?.photos.isEmpty == true {
                ContentUnavailableView("Marked by Hand", systemImage: "hand.draw",
                                       description: Text("No photos here yet: it counts as visited because you marked it."))
            } else if list.isEmpty {
                ContentUnavailableView("No Photos", systemImage: "photo",
                                       description: Text("Open Photos once to load the archive."))
            } else {
                PhotoGridView(indices: list, selecting: $selecting, selection: $selection, anchorBottom: false)
            }
        }
        .navigationTitle(unit?.name ?? "Place")
        .navigationSubtitle(subtitle(unit, count: list.count))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if env.atlas.isMarked(unitID) {
                Button("Unmark", systemImage: "xmark.circle") { env.atlas.unmark(unitID) }
                    .accessibilityHint("Photos taken here keep it visited")
            }
        }
        .photoViewerHost()
    }

    /// Positions in the Photos library, newest first, of the unit's photos (of the year when one is chosen).
    private func indices(_ unit: AtlasUnit?) -> [Int] {
        guard let unit else { return [] }
        let photos = env.photos
        return unit.photos.compactMap { id -> Int? in
            guard let i = photos.byID[id] else { return nil }
            if let year, photos.photos[i].year != year { return nil }
            return i
        }
    }

    private func subtitle(_ unit: AtlasUnit?, count: Int) -> String {
        guard let unit else { return "" }
        var parts = ["\(count.formatted()) photo\(count == 1 ? "" : "s")"]
        if unit.manual { parts.append("marked by hand") }
        if let first = unit.firstDay { parts.append("since \(AtlasFormat.day(first))") }
        return parts.joined(separator: " · ")
    }
}

/// List fallback: the visited countries and their units, most days first; and the data sources.
struct AtlasListView: View {
    @Environment(AppEnvironment.self) private var env
    let year: Int?
    var countryID: String? = nil
    @State private var unit: AtlasUnitRoute?

    var body: some View {
        List {
            if let file = env.atlas.file {
                let stats = AtlasStats.compute(file, year: year)
                let regions = Dictionary(file.regions.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                Section {
                    Text(stats.summary).font(.headline)
                }
                ForEach(stats.countries.filter { countryID == nil || $0.id == countryID }) { c in
                    Section {
                        ForEach(units(file, c.id)) { u in
                            Button { unit = AtlasUnitRoute(id: u.id) } label: { row(u, regions) }
                                .buttonStyle(.plain)
                        }
                    } header: {
                        Text(c.name)
                    } footer: {
                        Text("\(c.headline) · \(c.regions) / \(c.totalRegions) \(c.regionLabel)")
                    }
                }
                Section("Map Data") {
                    NavigationLink("Sources and Licences") { AtlasSourcesView() }
                }
            }
        }
        .navigationTitle(countryID.flatMap { env.atlas.file?.country($0)?.name } ?? "Places")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $unit) { u in AtlasUnitView(unitID: u.id, year: year) }
    }

    private func units(_ file: AtlasFile, _ country: String) -> [AtlasUnit] {
        file.units.filter { $0.c == country && $0.visited(in: year) }
            .sorted { ($0.days(in: year).count, $1.name) > ($1.days(in: year).count, $0.name) }
    }

    private func row(_ u: AtlasUnit, _ regions: [String: String]) -> some View {
        let days = u.days(in: year)
        let level = AtlasShade.level(days: days.count, photos: u.photos.count, manual: u.manual)
        let c = AtlasPalette.green(level: level, dark: false)
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(red: c.r, green: c.g, blue: c.b))
                .frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(u.name)
                Text([u.r.flatMap { regions[$0] }, days.first.map { "since \(AtlasFormat.day($0))" }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if u.manual && u.photos.isEmpty {
                Image(systemName: "hand.draw")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Marked by hand")
            } else {
                Text(AtlasFormat.days(max(days.count, 1)))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Attribution of the boundary data (from each country's sources) and of the base layers.
struct AtlasSourcesView: View {
    @Environment(AppEnvironment.self) private var env

    static let fixed: [AtlasSource] = [
        AtlasSource(name: "Natural Earth, admin-0 countries 1:10m", licence: "Public domain",
                    url: "https://www.naturalearthdata.com"),
        AtlasSource(name: "geoBoundaries (Runfola et al. 2020)", licence: "CC BY 4.0 (database); each country's own licence",
                    url: "https://www.geoboundaries.org"),
        AtlasSource(name: "ISTAT, confini delle unità amministrative", licence: "CC BY 4.0",
                    url: "https://www.istat.it"),
        AtlasSource(name: "flag-icons by Panayiotis Lipiridis", licence: "MIT", url: "https://github.com/lipis/flag-icons"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(Self.fixed, id: \.self) { source($0) }
            } footer: {
                Text("Places are worked out on your PC from your photos' positions; no position is sent to a geocoder.")
            }
            if let file = env.atlas.file {
                ForEach(file.countries.filter { !$0.sources.isEmpty }) { c in
                    Section(c.name) {
                        ForEach(c.sources, id: \.self) { source($0) }
                    }
                }
            }
        }
        .navigationTitle("Map Data")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func source(_ s: AtlasSource) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let u = s.url, let url = URL(string: u), u.hasPrefix("http") {
                Link(s.name, destination: url)
            } else {
                Text(s.name)
            }
            if let l = s.licence {
                Text(l).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
