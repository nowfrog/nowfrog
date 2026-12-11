import SwiftUI
import NowfrogCore

enum ExplorePage: String, CaseIterable, Identifiable {
    case explore = "Explore"
    case tags = "Tags"
    case profile = "Profile"
    var id: String { rawValue }
}

enum ExploreRoute: Hashable {
    case tag(String)
}

/// What the full-screen viewer shows: a list of photo ids and the one it opens on.
struct ExploreViewerItem: Identifiable {
    let id = UUID()
    let ids: [String]
    let start: String
}

/// ExploreIT: the Instagram-like photo collection (Explore grid, Tags, liked-photos Profile), with uploads
/// (one or many, also from Shortcuts) that wait offline and go up one by one.
struct ExploreITView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var page: ExplorePage = .explore
    @State private var showUpload = false
    @State private var showSettings = false
    @State private var showLogin = false
    @State private var loggedIn = true

    var body: some View {
        @Bindable var model = env.exploreit
        content
            .background(Color(.systemBackground))
            .navigationTitle("ExploreIT")
            .navigationBarTitleDisplayMode(.inline)
            // The page picker is the first row of each page's scroll content (`ExplorePagePicker`), never pinned:
            // in Diary the group's switch is the title menu, so the screen has one segmented control. Only the
            // upload strip stays in a bar, with the navigation bar's edge effect over the photos under it.
            .safeAreaBar(edge: .top, spacing: 0) { ExploreUploadStrip() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("ExploreIT Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showUpload = true
                    } label: {
                        Image(systemName: "plus.app")
                    }
                    .accessibilityLabel("New post")
                }
            }
            .navigationDestination(for: ExploreRoute.self) { route in
                switch route {
                case .tag(let name): ExploreTagView(tag: name)
                }
            }
            .sheet(isPresented: $showUpload) { ExploreUploadView() }
            .sheet(isPresented: $showSettings, onDismiss: refreshLogin) { ExploreSettingsView() }
            .sheet(isPresented: $showLogin, onDismiss: refreshLogin) { LoginSheet(service: .exploreit) }
            .alert("ExploreIT", isPresented: $model.hasError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .overlay(alignment: .bottom) { ExploreToast() }
            .task {
                env.exploreit.start()
                loggedIn = await env.isLoggedIn(.exploreit)
            }
    }

    private func refreshLogin() {
        Task { loggedIn = await env.isLoggedIn(.exploreit) }
    }

    @ViewBuilder private var content: some View {
        let model = env.exploreit
        if !loggedIn && model.photos.isEmpty {
            ContentUnavailableView {
                Label("Log in to ExploreIT", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("Your photos stay on the ExploreIT server; nowfrog keeps a copy for offline browsing.")
            } actions: {
                Button("Log In") { showLogin = true }.buttonStyle(.borderedProminent).tint(ExplorePalette.action)
            }
        } else {
            switch page {
            case .explore: ExploreHomeView(page: $page, onUpload: { showUpload = true })
            case .tags: ExploreTagsView(page: $page)
            case .profile: ExploreProfileView(page: $page)
            }
        }
    }
}

/// ExploreIT's page switcher (Explore / Tags / Profile), the first row of each page's scroll content.
struct ExplorePagePicker: View {
    @Binding var page: ExplorePage

    var body: some View {
        SectionPagePicker(title: "Page", selection: $page)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
    }
}

/// Explore: every photo in the chosen order, three to a row with 1 pt gutters.
struct ExploreHomeView: View {
    @Binding var page: ExplorePage
    let onUpload: () -> Void
    @Environment(AppEnvironment.self) private var env
    @State private var viewer: ExploreViewerItem?

    var body: some View {
        let model = env.exploreit
        ScrollView {
            ExplorePagePicker(page: $page)
            if model.loaded && model.explore.isEmpty {
                ContentUnavailableView {
                    Label("No posts yet", systemImage: "photo.on.rectangle")
                } description: {
                    Text("Add photos from your library or from Files.")
                } actions: {
                    Button("New Post", action: onUpload).buttonStyle(.borderedProminent).tint(ExplorePalette.action)
                }
                .padding(.top, 60)
            } else {
                ExploreGrid(photos: model.explore) { photo in
                    viewer = ExploreViewerItem(ids: model.explore.map(\.id), start: photo.id)
                }
                if model.loaded {
                    Text(model.explore.count == 1 ? "1 post" : "\(model.explore.count) posts")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 16)
                }
            }
        }
        .scrollBounceBehavior(model.explore.isEmpty ? .basedOnSize : .automatic)
        .refreshable { await env.exploreit.syncNow() }
        .exploreViewer($viewer)
    }
}

struct ExploreGrid: View {
    let photos: [ExplorePhoto]
    var selectedId: String? = nil
    let onTap: (ExplorePhoto) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 1), count: 3)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 1) {
            ForEach(photos) { photo in
                ExploreThumb(photo: photo, selected: photo.id == selectedId)
                    .onTapGesture { onTap(photo) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(photo.tags.isEmpty ? "Photo" : photo.tags.map { "#\($0)" }.joined(separator: " "))
            }
        }
    }
}

/// "Uploading 3 photos…" under the page picker while uploads wait.
struct ExploreUploadStrip: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        let model = env.exploreit
        let state = env.statuses[.exploreit]?.state
        if let p = model.preparing {
            strip("Preparing \(p.done) of \(p.total)…", progress: Double(p.done) / Double(max(1, p.total)))
        } else if model.uploadsWaiting > 0 {
            let n = model.uploadsWaiting
            let what = n == 1 ? "1 photo" : "\(n) photos"
            switch state {
            case .some(.offline): strip("\(what) waiting · offline", progress: nil, spinning: false)
            case .some(.loginExpired): strip("\(what) waiting · log in again in Settings", progress: nil, spinning: false)
            default: strip("Uploading \(what)…", progress: nil)
            }
        }
    }

    private func strip(_ text: String, progress: Double?, spinning: Bool = true) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                if spinning && progress == nil { ProgressView().controlSize(.mini) }
                Text(text).font(.caption.weight(.medium))
                Spacer(minLength: 0)
            }
            if let progress {
                ProgressView(value: progress).tint(ExplorePalette.action)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .foregroundStyle(.secondary)
    }
}

struct ExploreToast: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        if let text = env.exploreit.toast {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: Capsule())
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(2.5))
                    withAnimation { env.exploreit.toast = nil }
                }
        }
    }
}

/// Presents the full-screen viewer; tapping a tag in it closes it and opens that tag's page.
struct ExploreViewerHost: ViewModifier {
    @Binding var item: ExploreViewerItem?
    @State private var pushedTag: String?
    @State private var pendingTag: String?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $item, onDismiss: {
                if let t = pendingTag {
                    pendingTag = nil
                    pushedTag = t
                }
            }) { v in
                ExploreViewer(ids: v.ids, start: v.start) { tag in
                    pendingTag = tag
                    item = nil
                }
            }
            .navigationDestination(item: $pushedTag) { ExploreTagView(tag: $0) }
    }
}

extension View {
    func exploreViewer(_ item: Binding<ExploreViewerItem?>) -> some View {
        modifier(ExploreViewerHost(item: item))
    }
}
