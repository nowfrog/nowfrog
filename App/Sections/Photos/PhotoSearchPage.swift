import SwiftUI
import NowfrogCore

/// Search, as in Photos: before typing, recent searches, people, places and categories to start from; while typing,
/// results grouped as Top, People, Places, Categories, Albums and Photos. The field lives in the bottom glass bar
/// (`PhotosView`), never in the navigation bar. The filter chips (type, year, place, people, album, camera, favorites,
/// no date) narrow the photos.
struct PhotoSearchPage: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var query: String
    @Binding var filter: PhotoFilter
    @Binding var selecting: Bool
    @Binding var selection: Set<String>
    let recent: [String]
    let onSearch: (String) -> Void
    let clearRecent: () -> Void
    @State private var results: [Int]?
    @State private var searching = false

    private var model: PhotosModel { env.photos }
    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                PhotoFilterBar(filter: $filter)
                    .padding(.top, 4)
                if trimmed.isEmpty && filter.isEmpty {
                    suggestions
                } else {
                    resultsView
                }
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: SearchKey(query: trimmed, filter: filter, loaded: model.photos.count, index: model.index != nil)) {
            let q = trimmed
            if q.isEmpty {
                results = filter.isEmpty ? nil : model.indices(filter)
                return
            }
            searching = true
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let r = await model.search(q, filter: filter)
            guard !Task.isCancelled else { return }
            results = r
            searching = false
        }
    }

    private struct SearchKey: Hashable {
        var query: String
        var filter: PhotoFilter
        var loaded: Int
        var index: Bool
    }

    // MARK: Suggestions

    @ViewBuilder
    private var suggestions: some View {
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Recent Searches").font(.title3.weight(.bold))
                    Spacer()
                    Button("Clear", action: clearRecent).font(.subheadline)
                }
                .padding(.horizontal, 20)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(recent, id: \.self) { r in
                            Button {
                                query = r
                            } label: {
                                Label(r, systemImage: "clock.arrow.circlepath").chipStyle()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
        let people = Array(model.people.filter { $0.name != nil }.prefix(16))
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("People").font(.title3.weight(.bold)).padding(.horizontal, 20)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(people) { p in
                            NavigationLink(value: PhotosRoute.person(p.cluster)) { PersonCell(person: p, size: 68) }
                                .buttonStyle(.plain)
                                .simultaneousGesture(TapGesture().onEnded { if let n = p.name { onSearch(n) } })
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
        let places = Array(model.places.prefix(12))
        if !places.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Places").font(.title3.weight(.bold)).padding(.horizontal, 20)
                ChipFlowLayout(spacing: 8) {
                    ForEach(places) { p in
                        NavigationLink(value: PhotosRoute.place(p.place)) {
                            Label(p.city, systemImage: "mappin.and.ellipse").chipStyle()
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        let cats = Array(model.categories.filter { $0.group != "colors" }.prefix(12))
        if !cats.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Categories").font(.title3.weight(.bold)).padding(.horizontal, 20)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                    ForEach(cats) { c in
                        NavigationLink(value: PhotosRoute.category(c.t)) {
                            PhotoCategoryTile(category: c, size: 108)
                        }
                        .buttonStyle(PhotoCardPressStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        if recent.isEmpty && people.isEmpty && places.isEmpty && cats.isEmpty {
            ContentUnavailableView("Search Your Photos", systemImage: "magnifyingglass",
                                   description: Text("Try a thing, a person, a place or a year: “barca”, “Maria”, “Sicilia 2019”."))
                .padding(.top, 60)
        }
    }

    // MARK: Results

    private struct Entity: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let route: PhotosRoute
        let cover: PhotoEntry?
        let face: (Int, PhotoEntry)?
        let count: Int
        let prefix: Bool
    }

    private func matches(_ name: String) -> (hit: Bool, prefix: Bool) {
        let q = trimmed
        guard !q.isEmpty else { return (false, false) }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let prefix = words.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
            || name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        return (prefix || name.localizedStandardContains(q), prefix)
    }

    private var peopleHits: [Entity] {
        model.people.compactMap { p in
            guard let n = p.name else { return nil }
            let m = matches(n)
            guard m.hit else { return nil }
            let cover = p.cover.flatMap(model.photo)
            return Entity(id: "p\(p.cluster)", title: n, subtitle: "\(p.count.formatted()) photos", symbol: "person.crop.circle",
                          route: .person(p.cluster), cover: cover, face: cover.map { (p.cluster, $0) }, count: p.count, prefix: m.prefix)
        }
    }

    private var placeHits: [Entity] {
        var out: [Entity] = model.places.compactMap { s in
            let m = matches(s.city)
            guard m.hit else { return nil }
            return Entity(id: "l\(s.place)", title: s.city, subtitle: PhotoFacetPicker.countryName(s.place.components(separatedBy: ", ").last ?? ""),
                          symbol: "mappin.and.ellipse", route: .place(s.place), cover: s.cover.flatMap(model.photo), face: nil,
                          count: s.count, prefix: m.prefix)
        }
        for c in model.facets.countries {
            let name = PhotoFacetPicker.countryName(c.value)
            let m = matches(name)
            if m.hit {
                out.append(Entity(id: "c\(c.value)", title: name, subtitle: "Country", symbol: "globe.europe.africa",
                                  route: .country(c.value), cover: nil, face: nil, count: c.count, prefix: m.prefix))
            }
        }
        return out.sorted { $0.count > $1.count }
    }

    private var categoryHits: [Entity] {
        model.categories.compactMap { c in
            let m = matches(c.t)
            guard m.hit else { return nil }
            return Entity(id: "k\(c.key)", title: c.title, subtitle: PhotoCategory.groupTitle(c.group), symbol: "tag",
                          route: .category(c.t), cover: c.cover.flatMap(model.photo), face: nil, count: c.n, prefix: m.prefix)
        }
    }

    private var albumHits: [Entity] {
        model.library.albums.compactMap { a in
            let m = matches(a.name)
            guard m.hit else { return nil }
            return Entity(id: "a\(a.id)", title: a.name, subtitle: "Album", symbol: "rectangle.stack", route: .album(a.id),
                          cover: a.coverID.flatMap(model.photo), face: nil, count: a.photos.count, prefix: m.prefix)
        }
    }

    @ViewBuilder
    private var resultsView: some View {
        let hasQuery = !trimmed.isEmpty
        let people = hasQuery ? peopleHits : []
        let places = hasQuery ? Array(placeHits.prefix(12)) : []
        let cats = hasQuery ? Array(categoryHits.prefix(16)) : []
        let albums = hasQuery ? albumHits : []
        let top = Array((people + places + cats + albums).filter(\.prefix).sorted { $0.count > $1.count }.prefix(4))
        let photos = results ?? []

        if !top.isEmpty {
            group("Top") {
                VStack(spacing: 0) {
                    ForEach(top) { e in
                        NavigationLink(value: e.route) { entityRow(e) }
                            .buttonStyle(.plain)
                            .simultaneousGesture(TapGesture().onEnded { onSearch(trimmed) })
                        if e.id != top.last?.id { Divider().padding(.leading, 76) }
                    }
                }
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 16)
            }
        }
        if !people.isEmpty {
            group("People") {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(people) { e in
                            if case .person(let c) = e.route, let p = model.person(c) {
                                NavigationLink(value: e.route) { PersonCell(person: p, size: 68) }.buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
        if !places.isEmpty {
            group("Places") { entityStrip(places) }
        }
        if !cats.isEmpty {
            group("Categories") {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(cats) { e in
                            if case .category(let t) = e.route, let c = model.category(t) {
                                NavigationLink(value: e.route) { PhotoCategoryTile(category: c, size: 112) }
                                    .buttonStyle(PhotoCardPressStyle())
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
        if !albums.isEmpty {
            group("Albums") { entityStrip(albums) }
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Photos").font(.title3.weight(.bold))
                if !photos.isEmpty {
                    Text(photos.count.formatted()).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                if searching { ProgressView().controlSize(.small) }
                if photos.count > 60 {
                    NavigationLink("See All", value: PhotosRoute.search(trimmed, filter))
                        .font(.subheadline)
                        .simultaneousGesture(TapGesture().onEnded { onSearch(trimmed) })
                }
            }
            .padding(.horizontal, 20)
            if photos.isEmpty {
                if results != nil && !searching {
                    Text(hasQuery ? "No photos match “\(trimmed)”." : "No photos match all these filters.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                }
            } else {
                PhotoGridContent(indices: Array(photos.prefix(600)), columns: 4, selecting: $selecting, selection: $selection,
                                 viewerList: photos)
            }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.bold)).padding(.horizontal, 20)
            content()
        }
    }

    private func entityRow(_ e: Entity) -> some View {
        HStack(spacing: 14) {
            Group {
                if let f = e.face {
                    PhotoFaceThumb(entry: f.1, box: model.faceBox(f.0, in: f.1))
                } else if let c = e.cover {
                    PhotoThumb(entry: c).clipShape(.rect(cornerRadius: 10, style: .continuous))
                } else {
                    Image(systemName: e.symbol)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 10, style: .continuous))
                }
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 1) {
                Text(e.title).font(.body.weight(.semibold)).lineLimit(1)
                Text(e.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(e.count.formatted()).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func entityStrip(_ list: [Entity]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(list) { e in
                    NavigationLink(value: e.route) {
                        PhotoCollectionTile(cover: e.cover, title: e.title, count: e.count, symbol: e.symbol, size: 128)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
    }
}
