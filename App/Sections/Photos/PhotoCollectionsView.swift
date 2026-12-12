import SwiftUI
import NowfrogCore

/// Albums: cover, name and count; create, rename, delete (the photos stay in the library).
struct PhotoAlbumsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var naming: AlbumNaming?
    @State private var deleting: PhotoAlbum?

    struct AlbumNaming: Identifiable {
        let id = UUID()
        var album: PhotoAlbum?
        var name: String
    }

    private var model: PhotosModel { env.photos }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 14)], spacing: 18) {
                NavigationLink {
                    PhotoCollectionView(title: "Favorites", filter: PhotoFilter(favorites: true))
                } label: {
                    card(cover: model.library.favorites.first, name: "Favorites", count: model.library.favorites.count, symbol: "heart.fill")
                }
                ForEach(model.library.albums) { album in
                    NavigationLink {
                        PhotoCollectionView(title: album.name, filter: PhotoFilter(album: album.id), album: album.id)
                    } label: {
                        card(cover: album.coverID, name: album.name, count: album.photos.count, symbol: "rectangle.stack")
                    }
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") { naming = AlbumNaming(album: album, name: album.name) }
                        Button("Delete Album", systemImage: "trash", role: .destructive) { deleting = album }
                    }
                }
            }
            .padding()
        }
        .buttonStyle(.plain)
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button("New Album", systemImage: "plus") { naming = AlbumNaming(album: nil, name: "") }
            }
        }
        .alert(naming?.album == nil ? "New Album" : "Rename Album", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming?.name ?? "" }, set: { naming?.name = $0 }))
            Button("Cancel", role: .cancel) { naming = nil }
            Button("Save") {
                guard let n = naming else { return }
                let name = n.name
                Task {
                    if let a = n.album { await model.renameAlbum(a.id, name) } else { await model.createAlbum(name) }
                }
                naming = nil
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Album", role: .destructive) {
                if let a = deleting { Task { await model.deleteAlbum(a.id) } }
                deleting = nil
            }
        } message: {
            Text("The photos stay in the library.")
        }
    }

    private func card(cover: String?, name: String, count: Int, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let id = cover, let p = model.photo(id) {
                        PhotoThumb(entry: p)
                    } else {
                        ZStack {
                            Rectangle().fill(Color.secondary.opacity(0.15))
                            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text("\(count)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The photos of an album, a person or the favorites, with selection.
struct PhotoCollectionView: View {
    @Environment(AppEnvironment.self) private var env
    let title: String
    let filter: PhotoFilter
    var album: String?
    var person: Int?
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var naming = false
    @State private var name = ""
    @State private var merging = false

    private var model: PhotosModel { env.photos }

    var body: some View {
        let list = model.indices(filter)
        Group {
            if list.isEmpty {
                ContentUnavailableView("No Photos", systemImage: "photo", description: Text("Nothing here yet."))
            } else {
                PhotoGridView(groups: [PhotoGroup(id: "c", title: nil, indices: list)], selecting: $selecting, selection: $selection)
            }
        }
        .navigationTitle(person.flatMap { model.library.personName($0) } ?? title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? "Cancel" : "Select") {
                    selecting.toggle()
                    selection = []
                }
            }
            if let album, selecting, selection.count == 1, let id = selection.first {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Make Cover", systemImage: "photo.badge.checkmark") {
                        Task { await model.setCover(album, id) }
                    }
                }
            }
            if let person {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Name…", systemImage: "pencil") {
                            name = model.library.personName(person) ?? ""
                            naming = true
                        }
                        Button("Merge With…", systemImage: "person.2") { merging = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting { PhotoSelectionBar(selection: $selection, selecting: $selecting, album: album) }
        }
        .overlay(alignment: .bottom) { PhotoToast() }
        .alert("Name", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let person { Task { await model.namePerson(person, name) } }
            }
        }
        .sheet(isPresented: $merging) {
            if let person { PhotoMergePicker(cluster: person).environment(env) }
        }
    }
}

/// People: one face per person (merged clusters folded in), named first.
struct PhotoPeopleView: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let people = env.photos.people
        if people.isEmpty {
            ContentUnavailableView("No People", systemImage: "person.2", description: Text("Faces appear here once the PC has indexed them."))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 14)], spacing: 16) {
                    ForEach(people) { person in
                        NavigationLink {
                            PhotoCollectionView(title: person.name ?? "Unnamed", filter: PhotoFilter(person: person.cluster), person: person.cluster)
                        } label: {
                            PersonCell(person: person)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
    }
}

private struct PersonCell: View {
    @Environment(AppEnvironment.self) private var env
    let person: PhotosModel.Person

    var body: some View {
        VStack(spacing: 4) {
            if let id = person.cover, let p = env.photos.photo(id) {
                PhotoFaceThumb(entry: p, box: env.photos.faceBox(person.cluster, in: p))
                    .frame(width: 84, height: 84)
            } else {
                Circle().fill(Color.secondary.opacity(0.2)).frame(width: 84, height: 84)
            }
            Text(person.name ?? "Add Name")
                .font(.caption.weight(person.name == nil ? .regular : .semibold))
                .foregroundStyle(person.name == nil ? .secondary : .primary)
                .lineLimit(1)
            Text("\(person.count)").font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Picks the person a cluster is the same as.
struct PhotoMergePicker: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let cluster: Int

    var body: some View {
        NavigationStack {
            List {
                let me = env.photos.library.effectiveCluster(cluster)
                ForEach(env.photos.people.filter { $0.cluster != me }) { p in
                    Button {
                        Task { await env.photos.merge(cluster, into: p.cluster) }
                        dismiss()
                    } label: {
                        HStack {
                            if let id = p.cover, let e = env.photos.photo(id) {
                                PhotoFaceThumb(entry: e, box: env.photos.faceBox(p.cluster, in: e)).frame(width: 44, height: 44)
                            }
                            Text(p.name ?? "Unnamed (\(p.count))")
                        }
                    }
                }
            }
            .navigationTitle("Same Person As")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Adds photos to an album, or to a new one.
struct PhotoAlbumPicker: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    let ids: [String]
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Button("New Album…", systemImage: "plus") { creating = true }
                ForEach(env.photos.library.albums) { a in
                    Button {
                        Task { await env.photos.addToAlbum(a.id, ids) }
                        dismiss()
                    } label: {
                        LabeledContent(a.name, value: "\(a.photos.count)")
                    }
                }
            }
            .navigationTitle("Add to Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New Album", isPresented: $creating) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let n = name
                    Task { await env.photos.createAlbum(n, photos: ids) }
                    dismiss()
                }
            }
        }
    }
}
