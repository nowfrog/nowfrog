import SwiftUI
import UIKit
import NowfrogCore

/// The TikTok-style full-screen feed (PhotoGrid.tsx): black, one photo per page, swipe up/down. The thumbnail
/// shows first and cross-fades to the 1600 px copy; the next photos are preloaded. Unlike the web it covers the
/// whole list it was opened from (bug B20).
struct ExploreViewer: View {
    let ids: [String]
    let start: String
    let onTag: (String) -> Void
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var current: String?
    @State private var editing = false
    @State private var editText = ""
    @State private var confirmDelete = false
    @State private var sharing: ExploreSharedFile?
    @State private var downloading = false
    @FocusState private var editFocused: Bool

    init(ids: [String], start: String, onTag: @escaping (String) -> Void) {
        self.ids = ids
        self.start = start
        self.onTag = onTag
        _current = State(initialValue: start)
    }

    private var liveIds: [String] { ids.filter { env.exploreit.photo($0) != nil } }
    private var photo: ExplorePhoto? { current.flatMap { env.exploreit.photo($0) } }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(liveIds, id: \.self) { id in
                        if let p = env.exploreit.photo(id) {
                            ExploreViewerPage(photo: p)
                                .containerRelativeFrame([.horizontal, .vertical])
                                .id(id)
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
            .onAppear { proxy.scrollTo(start) }
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottom) { bottomBar }
        .overlay { if editing { editOverlay } }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .onChange(of: current) { prefetch() }
        .onChange(of: liveIds) {
            // The open photo was deleted: show the next one, or close when nothing is left.
            if liveIds.isEmpty { dismiss() } else if let c = current, !liveIds.contains(c) { current = liveIds.first }
        }
        .onAppear(perform: prefetch)
        .confirmationDialog("Are you sure you want to delete this photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let id = current { advance(from: id); env.exploreit.delete(id) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $sharing) { ExploreShareSheet(items: [$0.url]) }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(spacing: 22) {
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Close")
            Spacer()
            if downloading {
                ProgressView().tint(.white)
            } else {
                Button { share() } label: { Image(systemName: "square.and.arrow.down") }
                    .accessibilityLabel("Save or share the original")
            }
            Button {
                editText = photo?.hashtags ?? ""
                editing = true
                editFocused = true
            } label: { Image(systemName: "pencil") }
                .accessibilityLabel("Edit tags")
            Button { confirmDelete = true } label: { Image(systemName: "trash").foregroundStyle(ExplorePalette.destructive) }
                .accessibilityLabel("Delete")
        }
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .background(LinearGradient(colors: [.black.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    @ViewBuilder private var bottomBar: some View {
        if let photo {
            HStack(alignment: .bottom, spacing: 12) {
                ScrollView(.vertical, showsIndicators: false) {
                    ExploreTagFlow(tags: photo.tags) { onTag($0) }
                }
                .frame(maxHeight: 110)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    if photo.pendingUpload {
                        Image(systemName: "icloud.and.arrow.up")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .accessibilityLabel("Waiting to upload")
                    }
                    Button {
                        env.exploreit.toggleLike(photo.id)
                    } label: {
                        Image(systemName: photo.liked ? "heart.fill" : "heart")
                            .font(.system(size: 28))
                            .foregroundStyle(photo.liked ? ExplorePalette.like : .white)
                            .shadow(color: .black.opacity(0.5), radius: 3)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .accessibilityLabel(photo.liked ? "Unlike" : "Like")
                    .sensoryFeedback(.impact(weight: .light), trigger: photo.liked)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
    }

    private var editOverlay: some View {
        VStack(spacing: 14) {
            TextField("#nature #beautiful", text: $editText, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($editFocused)
                .padding(12)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white)
            HStack(spacing: 12) {
                Button("Cancel") { editing = false }
                    .buttonStyle(.bordered)
                    .clipShape(Capsule())
                Button("Save") {
                    if let id = current { env.exploreit.setHashtags(id, editText) }
                    editing = false
                }
                .buttonStyle(.borderedProminent)
                .tint(ExplorePalette.action)
                .clipShape(Capsule())
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.7).ignoresSafeArea())
    }

    // MARK: Actions

    private func prefetch() {
        guard let c = current, let i = liveIds.firstIndex(of: c) else { return }
        let names = [i + 1, i + 2, i - 1, i + 3].filter { liveIds.indices.contains($0) }
            .compactMap { env.exploreit.photo(liveIds[$0])?.filename }
        env.exploreit.images.prefetch(names, px: 1600)
    }

    private func advance(from id: String) {
        guard let i = liveIds.firstIndex(of: id) else { return }
        if i + 1 < liveIds.count { current = liveIds[i + 1] } else if i > 0 { current = liveIds[i - 1] }
    }

    private func share() {
        guard let photo, !downloading else { return }
        downloading = true
        Task {
            if let url = await env.exploreit.original(photo) { sharing = ExploreSharedFile(url: url) }
            downloading = false
        }
    }
}

struct ExploreViewerPage: View {
    let photo: ExplorePhoto
    @Environment(AppEnvironment.self) private var env
    @State private var thumb: UIImage?
    @State private var full: UIImage?

    var body: some View {
        ZStack {
            Color.black
            if let thumb {
                Image(uiImage: thumb).resizable().scaledToFit()
            }
            if let full {
                Image(uiImage: full).resizable().scaledToFit().transition(.opacity)
            }
            if thumb == nil && full == nil {
                ProgressView().tint(.white)
            }
        }
        .task(id: photo.filename) {
            let loader = env.exploreit.images
            if let hit = loader.cached(photo.filename, .view, px: 1600) { full = hit; return }
            thumb = loader.cached(photo.filename, .thumb, px: 300)
            if thumb == nil { thumb = await loader.image(photo.filename, .thumb, px: 300) }
            let img = await loader.image(photo.filename, .view, px: 1600)
            withAnimation(.easeInOut(duration: 0.3)) { full = img }
        }
    }
}

/// White `#tag` buttons with a shadow, wrapping over lines.
struct ExploreTagFlow: View {
    let tags: [String]
    let onTap: (String) -> Void

    var body: some View {
        ExploreFlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                Button("#\(tag)") { onTap(tag) }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
            }
        }
    }
}

/// Lays children left to right, wrapping to a new line when the width runs out.
struct ExploreFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

struct ExploreSharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ExploreShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
