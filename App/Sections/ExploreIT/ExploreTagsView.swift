import SwiftUI
import NowfrogCore

/// Every tag A–Z with its count and three previews (Tags.tsx). Tapping a preview opens that tag with the photo
/// already in the viewer: the tag page holds the whole tag, so it is always found (bug B6).
struct ExploreTagsView: View {
    @Binding var page: ExplorePage
    @Environment(AppEnvironment.self) private var env
    @State private var filter = ""
    @State private var openTag: ExploreTagOpen?

    private var shown: [ExploreTagSummary] {
        let all = env.exploreit.tags
        let q = ExploreTags.parse(filter).first ?? ""
        return q.isEmpty ? all : all.filter { $0.name.contains(q) }
    }

    var body: some View {
        let tags = shown
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ExplorePagePicker(page: $page)
                HStack(alignment: .firstTextBaseline) {
                    Text("Tags").font(.title2.weight(.bold))
                    Spacer()
                    Text(env.exploreit.tags.count == 1 ? "1 tag" : "\(env.exploreit.tags.count) tags")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                TextField("Find a tag", text: $filter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                ForEach(tags) { tag in
                    ExploreTagRow(tag: tag) { photo in
                        openTag = ExploreTagOpen(tag: tag.name, photo: photo.id)
                    }
                    Divider().padding(.leading, 16)
                }
                if env.exploreit.loaded && tags.isEmpty {
                    Text(filter.isEmpty ? "No tags yet. Add some from a photo's pencil button." : "No tag matches.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(16)
                }
            }
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await env.exploreit.syncNow() }
        .navigationDestination(item: $openTag) { ExploreTagView(tag: $0.tag, openPhoto: $0.photo) }
    }
}

struct ExploreTagOpen: Hashable {
    let tag: String
    let photo: String
}

struct ExploreTagRow: View {
    let tag: ExploreTagSummary
    let onPreview: (ExplorePhoto) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(value: ExploreRoute.tag(tag.name)) {
                HStack {
                    Text("#\(tag.name)").font(.headline)
                    Text("\(tag.count)").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            HStack(spacing: 2) {
                ForEach(tag.previews) { photo in
                    ExploreThumb(photo: photo)
                        .onTapGesture { onPreview(photo) }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Open photo in #\(tag.name)")
                }
                ForEach(0..<max(0, 3 - tag.previews.count), id: \.self) { _ in
                    Color.clear.aspectRatio(1, contentMode: .fit)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// One tag's photos (TagView.tsx): the whole tag, session-shuffled; "N posts" is the tag's total (bug B19).
struct ExploreTagView: View {
    let tag: String
    var openPhoto: String? = nil
    @Environment(AppEnvironment.self) private var env
    @State private var viewer: ExploreViewerItem?
    @State private var opened = false

    var body: some View {
        let photos = env.exploreit.photos(tagged: tag)
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text(photos.count == 1 ? "1 post" : "\(photos.count) posts")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                ExploreGrid(photos: photos) { photo in
                    viewer = ExploreViewerItem(ids: photos.map(\.id), start: photo.id)
                }
            }
        }
        .navigationTitle("#\(ExploreTags.parse(tag).first ?? tag)")
        .navigationBarTitleDisplayMode(.inline)
        .exploreViewer($viewer)
        .onAppear {
            guard !opened, let id = openPhoto, photos.contains(where: { $0.id == id }) else { return }
            opened = true
            viewer = ExploreViewerItem(ids: photos.map(\.id), start: id)
        }
    }
}
