import SwiftUI
import AVKit
import NowfrogCore

/// The lightbox: swipe between items, "i / n", zoomable images (pinch, double tap), videos with
/// controls, and favourite / tag / share / save / delete.
struct SmileViewer: View {
    @State var items: [SmileMedia]
    let start: String
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ""
    @State private var chrome = true
    @State private var categorize: SmileCategorizeTarget?
    @State private var share: SmileSharedFile?
    @State private var confirmDelete = false

    init(items: [SmileMedia], start: String) {
        _items = State(initialValue: items)
        self.start = start
    }

    private var index: Int { items.firstIndex { $0.key == selection } ?? 0 }
    private var current: SmileMedia? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        TabView(selection: $selection) {
            ForEach(items) { m in
                SmileViewerPage(media: m, active: m.key == selection)
                    .tag(m.key)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea()
        .onTapGesture { withAnimation { chrome.toggle() } }
        // The bars stay and only fade (rebuilt, the glass buttons appeared in a flash).
        .overlay(alignment: .top) { topBar.opacity(chrome ? 1 : 0).allowsHitTesting(chrome).accessibilityHidden(!chrome) }
        .overlay(alignment: .bottom) {
            if let m = current { bottomBar(m).opacity(chrome ? 1 : 0).allowsHitTesting(chrome).accessibilityHidden(!chrome) }
        }
        // Dark for this cover only: `.preferredColorScheme(.dark)` turned the whole window dark while it was up, so in
        // Light Mode the gallery underneath flashed dark on open and back on close.
        .environment(\.colorScheme, .dark)
        .background(SmileDarkPresentation().frame(width: 0, height: 0))
        .statusBarHidden(!chrome)
        .onAppear { selection = start }
        .sheet(item: $categorize) { SmileCategorizeSheet(keys: $0.keys) }
        .sheet(item: $share) { SmileShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .confirmationDialog("Delete this item?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteCurrent() }
        } message: {
            Text("It is removed from the cloud for every device.")
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark").font(.headline).padding(10)
            }
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("Close")
            Spacer()
            if items.count > 1 {
                Text("\(index + 1) / \(items.count)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 54)
    }

    private func bottomBar(_ m: SmileMedia) -> some View {
        VStack(spacing: 8) {
            VStack(spacing: 2) {
                Text(m.name).font(.footnote.weight(.semibold)).lineLimit(1)
                let line = [m.tag, m.model].compactMap { $0 }.joined(separator: " · ")
                if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary) }
                if let p = m.prompt { Text(p).font(.caption2).foregroundStyle(.secondary).lineLimit(3) }
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 22) {
                let fav = env.smileai.isFavorite(m.key)
                button(fav ? "heart.fill" : "heart", fav ? "Remove favourite" : "Favourite", tint: fav ? SmilePalette.red : .white) {
                    env.smileai.toggleFavorite(m.key)
                }
                if m.folder == .ai {
                    button("tag", "Tag") { categorize = SmileCategorizeTarget(keys: [m.key]) }
                }
                button("square.and.arrow.up", "Share") {
                    Task { if let url = await env.smileai.shareFile(m) { share = SmileSharedFile(url: url) } }
                }
                button("square.and.arrow.down", "Save to Photos") { Task { await env.smileai.saveToPhotos(m) } }
                button("trash", "Delete", tint: .red) { confirmDelete = true }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 36)
    }

    private func button(_ symbol: String, _ label: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func deleteCurrent() {
        guard let m = current else { return }
        let i = index
        env.smileai.delete(m.key)
        items.remove(at: i)
        if items.isEmpty { dismiss(); return }
        selection = items[min(i, items.count - 1)].key
    }
}

/// One page: a zoomable image or a video that plays while its page is shown.
struct SmileViewerPage: View {
    let media: SmileMedia
    let active: Bool
    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var failed = false

    var body: some View {
        ZStack {
            Color.black
            if media.isVideo {
                if let player {
                    VideoPlayer(player: player)
                } else if failed {
                    unavailable
                } else {
                    ProgressView()
                }
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .gesture(MagnifyGesture()
                        .onChanged { scale = max(1, lastScale * $0.magnification) }
                        .onEnded { _ in lastScale = scale })
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) { scale = scale > 1 ? 1 : 2.5; lastScale = scale }
                    }
            } else if failed {
                unavailable
            } else {
                ProgressView()
            }
        }
        .task(id: media.key) { await load() }
        .onChange(of: active) { _, on in
            if on { player?.play() } else { player?.pause() }
        }
        .onDisappear { player?.pause() }
    }

    private var unavailable: some View {
        ContentUnavailableView("Not available offline", systemImage: "icloud.slash")
    }

    private func load() async {
        let loader = env.smileai.loader
        if media.isVideo {
            guard player == nil else { return }
            guard let asset = await loader.asset(media) else { failed = true; return }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            player = p
            if active { p.play() }
        } else {
            // The thumbnail first (instant), then the original.
            if image == nil { image = loader.cachedThumbnail(media, px: 360) }
            if let url = await loader.file(media), let full = await SmileMediaLoader.decode(url, px: 2400) {
                image = full
            } else if image == nil {
                failed = true
            }
        }
    }
}

/// Makes the full-screen cover it sits in dark (its views and its status bar), without touching the screens under it.
private struct SmileDarkPresentation: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            darken()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            darken()
        }

        /// The cover's own controller: the top of this controller's parent chain.
        private func darken() {
            var top: UIViewController? = parent
            while let p = top?.parent { top = p }
            guard let top, top.overrideUserInterfaceStyle != .dark else { return }
            top.overrideUserInterfaceStyle = .dark
            top.setNeedsStatusBarAppearanceUpdate()
        }
    }
}
