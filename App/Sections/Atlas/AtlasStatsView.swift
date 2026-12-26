import SwiftUI
import NowfrogCore

/// Every number of the Atlas: the world (countries, share, continents, regions, places, first visit), the travel
/// numbers worked out on the phone from the photo dates (days abroad, longest trip, trip of the year, farthest place
/// from home), and the countries, each shown on the world map (`openCountry`). What the data cannot give is said, not
/// guessed.
struct AtlasStatsView: View {
    @Environment(AppEnvironment.self) private var env
    let year: Int?
    /// Back to the map, on this country.
    var openCountry: (String) -> Void = { _ in }

    private var model: AtlasModel { env.atlas }

    var body: some View {
        List {
            if let file = model.file {
                let stats = AtlasStats.compute(file, year: year)
                let world = AtlasWorldStats.compute(stats)
                Section(year.map { "The World in \(String($0))" } ?? "The World") {
                    row("Countries", "\(world.countries.formatted()) · \(world.sharePercent) of \(world.worldCountries)")
                    row("Continents", world.continents.isEmpty ? "—"
                        : "\(world.continents.count) / \(AtlasContinent.total) · " + world.continents.map(\.title).joined(separator: ", "))
                    row("Regions", world.regions.formatted())
                    row("Places", world.places.formatted())
                    if let first = world.firstDay { row("First visit", AtlasFormat.day(first)) }
                    if let last = world.lastDay { row("Last visit", AtlasFormat.day(last)) }
                }
                if let travel = model.travelStats() {
                    travelSection(travel)
                }
                Section("Countries") {
                    ForEach(stats.countries) { c in
                        Button {
                            openCountry(c.id)
                        } label: {
                            HStack(spacing: 12) {
                                Text(AtlasCountryDetail.flagEmoji(file.country(c.id)?.iso2 ?? "")).font(.title2)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.name)
                                    Text(c.marked && c.units == 0 ? "Marked by hand" : c.headline)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "map").font(.footnote).foregroundStyle(.tertiary)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows it on the map")
                    }
                }
                Section("Map Data") {
                    NavigationLink("Sources and Licences") { AtlasSourcesView() }
                }
            }
        }
        .navigationTitle("Numbers")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func travelSection(_ t: AtlasTravelStats) -> some View {
        let thisYear = year ?? Calendar.current.component(.year, from: Date())
        Section {
            row("Days abroad", t.daysAbroad.formatted())
            if let l = t.longest { row("Longest trip", trip(l)) }
            if let y = t.tripOfYear(thisYear) {
                row("Trip of \(String(thisYear))", trip(y))
            } else if t.longest != nil {
                row("Trip of \(String(thisYear))", "None yet")
            }
            if let f = t.farthest {
                row("Farthest from home", "\(f.name) · \(AtlasFormat.km(f.kilometres))")
            }
        } header: {
            Text("Travel")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("From the days your photos were taken; a trip is days abroad in a row (up to two days without photos in between). Worked out on this iPhone: no position is sent anywhere.")
                ForEach(t.missing, id: \.self) { Text($0) }
            }
        }
    }

    private func trip(_ t: AtlasTravelStats.Trip) -> String {
        let names = t.countries.map { model.file?.country($0)?.name ?? $0 }
        let when = t.start == t.end ? AtlasFormat.day(t.start) : "\(AtlasFormat.day(t.start)) – \(AtlasFormat.day(t.end))"
        return "\(AtlasFormat.days(t.length)) · \(names.joined(separator: ", ")) · \(when)"
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).multilineTextAlignment(.trailing)
        }
    }
}
