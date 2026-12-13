import SwiftUI
import NowfrogCore

/// Combinable filter chips over the grid and the search: Type, Year, Place, People, Album, Camera, Favorites, No Date.
struct PhotoFilterBar: View {
    @Environment(AppEnvironment.self) private var env
    @Binding var filter: PhotoFilter
    @State private var picking: Picking?

    enum Picking: String, Identifiable {
        case place, person, camera
        var id: String { rawValue }
    }

    private var model: PhotosModel { env.photos }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if !filter.isEmpty {
                    Button {
                        withAnimation(.snappy) { filter = PhotoFilter() }
                    } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .background(Capsule().fill(Color.secondary.opacity(0.18)))
                    .accessibilityLabel("Clear Filters")
                }
                typeChip
                yearChip
                chip(placeTitle, active: filter.place != nil || filter.country != nil) { picking = .place }
                chip(personTitle, active: filter.person != nil) { picking = .person }
                if !model.library.albums.isEmpty { albumChip }
                if !model.facets.cameras.isEmpty {
                    chip(filter.camera ?? "Camera", active: filter.camera != nil) { picking = .camera }
                }
                toggle("Favorites", on: $filter.favorites)
                if model.facets.undated > 0 { toggle("No Date", on: $filter.undated) }
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .sheet(item: $picking) { p in
            PhotoFacetPicker(kind: p, filter: $filter).environment(env)
        }
    }

    private var typeChip: some View {
        Menu {
            Picker("Type", selection: $filter.kind) {
                Text("Photos and Videos").tag(String?.none)
                Text("Photos").tag(String?.some("photo"))
                Text("Videos").tag(String?.some("video"))
            }
        } label: {
            chipLabel(filter.kind == "video" ? "Videos" : filter.kind == "photo" ? "Photos" : "Type", active: filter.kind != nil)
        }
    }

    private var yearChip: some View {
        Menu {
            Picker("Year", selection: $filter.year) {
                Text("Any Year").tag(Int?.none)
                ForEach(model.facets.years, id: \.value) { y in
                    Text(verbatim: "\(y.value)  (\(y.count))").tag(Int?.some(y.value))
                }
            }
        } label: {
            chipLabel(filter.year.map { String($0) } ?? "Year", active: filter.year != nil)
        }
    }

    private var albumChip: some View {
        Menu {
            Picker("Album", selection: $filter.album) {
                Text("Any Album").tag(String?.none)
                ForEach(model.library.albums) { a in Text(a.name).tag(String?.some(a.id)) }
            }
        } label: {
            chipLabel(filter.album.flatMap { model.library.album($0)?.name } ?? "Album", active: filter.album != nil)
        }
    }

    private var placeTitle: String {
        if let p = filter.place { return PhotoFacetPicker.cityTitle(p) }
        if let c = filter.country { return PhotoFacetPicker.countryName(c) }
        return "Place"
    }

    private var personTitle: String {
        guard let c = filter.person else { return "People" }
        return model.library.personName(c) ?? "Unnamed"
    }

    private func chip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(title, active: active) }.buttonStyle(.plain)
    }

    private func toggle(_ title: String, on: Binding<Bool>) -> some View {
        Button {
            withAnimation(.snappy) { on.wrappedValue.toggle() }
        } label: {
            chipLabel(title, active: on.wrappedValue, menu: false)
        }
        .buttonStyle(.plain)
    }

    private func chipLabel(_ title: String, active: Bool, menu: Bool = true) -> some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1)
            if menu { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)) }
        }
        .font(.subheadline.weight(active ? .semibold : .regular))
        .padding(.horizontal, 12)
        .frame(height: 30)
        .foregroundStyle(active ? Color.white : Color.primary)
        .background(Capsule().fill(active ? Color.accentColor : Color.secondary.opacity(0.18)))
    }
}

/// A searchable list for the long choices: places (countries, then towns), people, cameras.
struct PhotoFacetPicker: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let kind: PhotoFilterBar.Picking
    @Binding var filter: PhotoFilter
    @State private var text = ""

    private var model: PhotosModel { env.photos }

    static func countryName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
    }

    static func cityTitle(_ place: String) -> String {
        guard let r = place.range(of: ", ", options: .backwards) else { return place }
        return "\(place[..<r.lowerBound]), \(countryName(String(place[r.upperBound...])))"
    }

    private func hit(_ s: String) -> Bool {
        text.isEmpty || s.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    var body: some View {
        NavigationStack {
            List {
                switch kind {
                case .place:
                    let countries = model.facets.countries.filter { hit(Self.countryName($0.value)) || hit($0.value) }
                    if !countries.isEmpty {
                        Section("Countries") {
                            ForEach(countries, id: \.value) { c in
                                row(Self.countryName(c.value), count: c.count, selected: filter.country == c.value && filter.place == nil) {
                                    filter.place = nil
                                    filter.country = c.value
                                }
                            }
                        }
                    }
                    let places = model.facets.places.filter { hit(Self.cityTitle($0.value)) }
                    if !places.isEmpty {
                        Section("Towns") {
                            ForEach(places.prefix(400), id: \.value) { p in
                                row(Self.cityTitle(p.value), count: p.count, selected: filter.place == p.value) {
                                    filter.country = nil
                                    filter.place = p.value
                                }
                            }
                        }
                    }
                case .person:
                    let people = model.people.filter { hit($0.name ?? "") || (text.isEmpty && $0.name == nil) }
                    ForEach(people) { p in
                        Button {
                            filter.person = p.cluster
                            dismiss()
                        } label: {
                            HStack {
                                if let id = p.cover, let e = model.photo(id) {
                                    PhotoFaceThumb(entry: e, box: model.faceBox(p.cluster, in: e)).frame(width: 36, height: 36)
                                }
                                Text(p.name ?? "Unnamed").foregroundStyle(p.name == nil ? .secondary : .primary)
                                Spacer()
                                Text("\(p.count)").foregroundStyle(.secondary)
                                if filter.person == p.cluster { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                        .tint(.primary)
                    }
                case .camera:
                    ForEach(model.facets.cameras.filter { hit($0.value) }, id: \.value) { c in
                        row(c.value, count: c.count, selected: filter.camera == c.value) { filter.camera = c.value }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search", text: $text).autocorrectionDisabled()
                    if !text.isEmpty {
                        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
                .frame(height: 50)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            .navigationTitle(kind == .place ? "Place" : kind == .person ? "People" : "Camera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Any") {
                        switch kind {
                        case .place: filter.place = nil; filter.country = nil
                        case .person: filter.person = nil
                        case .camera: filter.camera = nil
                        }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, count: Int, selected: Bool, pick: @escaping () -> Void) -> some View {
        Button {
            pick()
            dismiss()
        } label: {
            HStack {
                Text(title)
                Spacer()
                Text("\(count)").foregroundStyle(.secondary)
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
        .tint(.primary)
    }
}
