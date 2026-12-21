import SwiftUI
import NowfrogCore

/// Which items the categorise sheet walks through (one for ✎, all untagged ones for the banner).
struct SmileCategorizeTarget: Identifiable {
    let id = UUID()
    let keys: [String]
}

/// Where the viewer opens.
struct SmileViewerTarget: Identifiable {
    let id = UUID()
    let items: [SmileMedia]
    let start: String
}

/// The AI gallery: type chips, tag and model chips, the "to tag" banner, the grid.
struct SmileGalleryView: View {
    let loggedIn: Bool
    let onLogIn: () -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var categorize: SmileCategorizeTarget?
    @State private var viewer: SmileViewerTarget?
    @State private var share: SmileSharedFile?
    @State private var confirmDelete: SmileMedia?

    var body: some View {
        @Bindable var model = env.smileai
        let items = model.gallery
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                PageSearchField()
                chips
                if model.showTagChips { tagChips }
                let untagged = model.untagged
                if !untagged.isEmpty {
                    Button {
                        categorize = SmileCategorizeTarget(keys: untagged.map(\.key))
                    } label: {
                        Label("\(untagged.count) item\(untagged.count == 1 ? "" : "s") to tag", systemImage: "tag")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(SmilePalette.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                if items.isEmpty {
                    emptyState
                } else {
                    grid(items)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(items.isEmpty ? .basedOnSize : .automatic)
        .contentSearchable(text: $model.filter.search, prompt: "Search names, tags, models, prompts")
        .refreshable { await env.sync(.smileai) }
        .sheet(item: $categorize) { target in
            SmileCategorizeSheet(keys: target.keys)
        }
        .fullScreenCover(item: $viewer) { target in
            SmileViewer(items: target.items, start: target.start)
        }
        .sheet(item: $share) { file in
            SmileShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .confirmationDialog("Delete this item?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible, presenting: confirmDelete) { m in
            Button("Delete", role: .destructive) { env.smileai.delete(m.key) }
        } message: { m in
            Text("\(m.name) is removed from the cloud for every device.")
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SmileTypeFilter.allCases, id: \.self) { t in
                    SmileChip(title: t.label, selected: env.smileai.filter.type == t) {
                        withAnimation(.snappy) { env.smileai.filter.type = t }
                    }
                }
                SmileChip(title: "✎ Tags", selected: env.smileai.showTagChips || env.smileai.filter.narrowsByTagOrModel) {
                    withAnimation(.snappy) { env.smileai.showTagChips.toggle() }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private var tagChips: some View {
        let model = env.smileai
        VStack(alignment: .leading, spacing: 8) {
            if !model.tags.isEmpty {
                SmileChipFlow(values: model.tags, selected: model.filter.tags, tint: SmilePalette.red) { t in
                    if model.filter.tags.contains(t) { model.filter.tags.remove(t) } else { model.filter.tags.insert(t) }
                }
            }
            if !model.models.isEmpty {
                SmileChipFlow(values: model.models, selected: model.filter.models, tint: .gray) { m in
                    if model.filter.models.contains(m) { model.filter.models.remove(m) } else { model.filter.models.insert(m) }
                }
            }
            if model.filter.narrowsByTagOrModel {
                Button("Clear tag filters") {
                    model.filter.tags = []
                    model.filter.models = []
                }
                .font(.caption.weight(.semibold))
            }
        }
    }

    private func grid(_ items: [SmileMedia]) -> some View {
        let n = env.smileai.columns
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: n)
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, m in
                SmileTile(media: m, px: n == 2 ? 520 : 360)
                    // The next rows are made while these are looked at (5 rows ahead).
                    .onAppear { env.smileai.loader.prefetch(Array(items.dropFirst(i + 1).prefix(n * 5)), px: n == 2 ? 520 : 360) }
                    .onTapGesture { viewer = SmileViewerTarget(items: items, start: m.key) }
                    .contextMenu { menu(m) }
            }
        }
    }

    @ViewBuilder private func menu(_ m: SmileMedia) -> some View {
        Button {
            categorize = SmileCategorizeTarget(keys: [m.key])
        } label: {
            Label("Tag…", systemImage: "tag")
        }
        Button {
            env.smileai.toggleFavorite(m.key)
        } label: {
            let fav = env.smileai.isFavorite(m.key)
            Label(fav ? "Remove Favourite" : "Favourite", systemImage: fav ? "heart.slash" : "heart")
        }
        Button {
            Task { if let url = await env.smileai.shareFile(m) { share = SmileSharedFile(url: url) } }
        } label: {
            Label("Share…", systemImage: "square.and.arrow.up")
        }
        Button {
            Task { await env.smileai.saveToPhotos(m) }
        } label: {
            Label("Save to Photos", systemImage: "square.and.arrow.down")
        }
        Divider()
        Button(role: .destructive) {
            confirmDelete = m
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    @ViewBuilder private var emptyState: some View {
        let model = env.smileai
        if model.media.isEmpty && !loggedIn {
            ContentUnavailableView {
                Label("SmileAI", systemImage: "sparkles")
            } description: {
                Text("Log in to your SmileAI cloud to bring the gallery and Shorts here. They stay available offline.")
            } actions: {
                Button("Log In", action: onLogIn).buttonStyle(.borderedProminent).tint(SmilePalette.red)
            }
            .padding(.top, 40)
        } else if model.media.isEmpty && !model.loaded {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        } else if model.media.filter({ $0.folder == .ai }).isEmpty {
            ContentUnavailableView("Nothing in the Gallery", systemImage: "photo.on.rectangle",
                                   description: Text("Upload photos and videos with the + button."))
                .padding(.top, 40)
        } else {
            ContentUnavailableView("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
                .padding(.top, 40)
        }
    }
}

/// A square gallery tile: picture, video mark, tag (red) and model (grey) badges, favourite, upload state.
struct SmileTile: View {
    let media: SmileMedia
    var px: Int = 360
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { SmileThumbView(media: media, px: px) }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .topLeading) {
                if media.isVideo {
                    Image(systemName: "play.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.45), in: Circle())
                        .padding(5)
                }
            }
            .overlay(alignment: .topTrailing) { status }
            .overlay(alignment: .bottomLeading) { badges }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var status: some View {
        if media.pendingUpload {
            let fraction = env.smileai.progress.fractions[media.key]
            ZStack {
                Circle().fill(.black.opacity(0.5))
                if let fraction {
                    Circle().trim(from: 0, to: fraction).stroke(.white, lineWidth: 2).rotationEffect(.degrees(-90)).padding(3)
                } else {
                    Image(systemName: "icloud.and.arrow.up").font(.caption2.weight(.bold)).foregroundStyle(.white)
                }
            }
            .frame(width: 24, height: 24)
            .padding(5)
        } else if env.smileai.isFavorite(media.key) {
            Image(systemName: "heart.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(SmilePalette.red)
                .padding(5)
                .background(.black.opacity(0.45), in: Circle())
                .padding(5)
        }
    }

    @ViewBuilder private var badges: some View {
        if media.tag != nil || media.model != nil {
            HStack(spacing: 3) {
                if let tag = media.tag { badge(tag, SmilePalette.red) }
                if let model = media.model { badge(model, Color.gray.opacity(0.85)) }
            }
            .padding(4)
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color, in: Capsule())
    }

    private var accessibility: String {
        var parts = [media.kindLabel, media.name]
        if let t = media.tag { parts.append("tag \(t)") }
        if let m = media.model { parts.append(m) }
        if env.smileai.isFavorite(media.key) { parts.append("favourite") }
        if media.pendingUpload { parts.append("waiting to upload") }
        return parts.joined(separator: ", ")
    }
}

struct SmileChip: View {
    let title: String
    let selected: Bool
    var tint: Color = SmilePalette.red
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? tint : Color.primary.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Chips that wrap onto several lines.
struct SmileChipFlow: View {
    let values: [String]
    let selected: Set<String>
    let tint: Color
    let toggle: (String) -> Void

    var body: some View {
        SmileFlowLayout(spacing: 6) {
            ForEach(values, id: \.self) { v in
                SmileChip(title: v, selected: selected.contains(v), tint: tint) { toggle(v) }
            }
        }
    }
}

struct SmileFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            x += size.width + spacing
            row = max(row, size.height)
        }
        return CGSize(width: width, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += row + spacing
                row = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}
