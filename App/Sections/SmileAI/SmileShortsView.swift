import SwiftUI
import AVFoundation
import PhotosUI
import NowfrogCore

/// Shorts (the web's Tiky): full-screen vertical pager, shuffled on every open with fresh uploads first, starts
/// muted, tap to pause, double-tap to switch fill / fit, pinch out to hide every control (they stay hidden, from video
/// to video) and pinch in to bring them back, AP = autoplay next, shuffle, upload, share, save, delete.
/// The order lives in `SmileShortsFeed` and follows every change of the store's list (uploads, renames, deletes, pulls).
struct SmileShortsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var feed = SmileShortsFeed()
    @State private var paused = false
    /// Double-tap: the current video shows the other way (fill ↔ fit). Back to automatic on the next video.
    @State private var flipped = false
    /// Pinched out: every control is hidden (only the video), until a pinch in.
    @State private var hidden = false
    @State private var players: SmileShortsPlayers?
    @State private var showPicker = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var share: SmileSharedFile?
    @State private var confirmDelete = false
    @State private var watchKey: String?
    @State private var watchAccum: TimeInterval = 0
    @State private var watchFrom: Date?

    private var current: String? { feed.current }

    /// The feed's keys as items, from the model's current list (never a copy taken at open).
    private var items: [SmileMedia] {
        let byKey = Dictionary(env.smileai.shorts.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        return feed.order.compactMap { byKey[$0] }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if feed.order.isEmpty {
                ContentUnavailableView("No Shorts", systemImage: "play.rectangle.on.rectangle",
                                       description: Text("Upload videos with the + button."))
            }
            pager
        }
        .overlay(alignment: .top) { topBar.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden) }
        .overlay(alignment: .bottomTrailing) {
            sideBar.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
        }
        // Dark for this cover only (`.preferredColorScheme` turned the whole window dark: a flash in Light Mode).
        .environment(\.colorScheme, .dark)
        .background(SmileDarkPresentation().frame(width: 0, height: 0))
        .statusBarHidden()
        .onAppear(perform: open)
        .onDisappear {
            finishWatch()
            players?.releaseAll()
        }
        .task(id: current) { await moved() }
        .task {
            while !Task.isCancelled {
                players?.tick()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        .onChange(of: env.smileai.freshShorts) { _, _ in listChanged() }
        .onChange(of: env.smileai.shorts.map(\.key)) { _, _ in listChanged() }
        .photosPicker(isPresented: $showPicker, selection: $picked, maxSelectionCount: 50, matching: .videos)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await env.smileai.importPicked(items, to: .tiky) }
        }
        .sheet(item: $share) { SmileShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .confirmationDialog("Delete this Short?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteCurrent() }
        } message: {
            Text("It is removed from the cloud, and the PC sync removes its copy too.")
        }
        .overlay(alignment: .bottom) { SmileToast() }
    }

    private var pager: some View {
        let list = items
        let total = list.count
        return ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.key) { i, m in
                    page(m, index: i, total: total)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $feed.current)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
    }

    private func page(_ m: SmileMedia, index: Int, total: Int) -> some View {
        let isCurrent = m.key == current
        return SmileShortPage(media: m, index: index, total: total, player: players?.players[m.key],
                              ready: players?.ready.contains(m.key) ?? false,
                              failed: players?.failed.contains(m.key) ?? false,
                              buffering: isCurrent && (players?.buffering ?? false),
                              paused: paused && isCurrent,
                              videoSize: players?.sizes[m.key],
                              flipped: flipped && isCurrent,
                              onTap: togglePause,
                              onDoubleTap: toggleFill,
                              hidden: hidden,
                              onPinch: { hide in withAnimation(.easeInOut(duration: 0.25)) { hidden = hide } })
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down").font(.headline).padding(10)
            }
            .glassEffect(.regular.interactive(), in: Circle())
            .accessibilityLabel("Close Shorts")
            Text("SHORTS")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .tracking(2)
                .foregroundStyle(SmilePalette.wordmark)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var sideBar: some View {
        VStack(spacing: 18) {
            if let key = current, let m = env.smileai.item(key) {
                moreMenu(m)
            }
            side("plus", "Upload videos") { showPicker = true }
            side(env.smileai.autoplayNext ? "forward.end.circle.fill" : "forward.end.circle", "Autoplay next",
                 tint: env.smileai.autoplayNext ? SmilePalette.purple : .white) {
                env.smileai.autoplayNext.toggle()
                env.smileai.savePrefs()
            }
            side("shuffle", "Shuffle") { reshuffle() }
                .disabled(feed.order.isEmpty)
            side(env.smileai.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", env.smileai.muted ? "Unmute" : "Mute") {
                env.smileai.muted.toggle()
                players?.muted = env.smileai.muted
            }
            // Only the video: the controls fade out until a pinch in (said once, the first time).
            side("arrow.up.left.and.arrow.down.right", "Full Screen") {
                withAnimation(.easeInOut(duration: 0.25)) { hidden = true }
                if !UserDefaults.standard.bool(forKey: "smileai.fullScreenHint") {
                    UserDefaults.standard.set(true, forKey: "smileai.fullScreenHint")
                    env.smileai.toast = "Pinch in to show the controls"
                }
            }
        }
        .padding(.trailing, 14)
        .padding(.bottom, 90)
    }

    private func moreMenu(_ m: SmileMedia) -> some View {
        Menu {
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
                confirmDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            sideLabel("ellipsis", tint: .white)
        }
        .accessibilityLabel("More")
    }

    private func side(_ symbol: String, _ label: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) { sideLabel(symbol, tint: tint) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private func sideLabel(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.title3.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 46, height: 46)
            .glassEffect(.regular.interactive(), in: Circle())
    }

    // MARK: Behaviour

    private func open() {
        let p = SmileShortsPlayers(loader: env.smileai.loader)
        p.muted = env.smileai.muted
        p.onEnded = { key in ended(key) }
        players = p
        var rng = SystemRandomNumberGenerator()
        var f = SmileShortsFeed()
        f.open(env.smileai.shorts, fresh: env.smileai.freshShorts, using: &rng)
        feed = f
    }

    /// The store's list or the session's uploads changed: the feed follows, and the players around the video on
    /// screen are refreshed when it stays the same (a new neighbour, a renamed upload).
    private func listChanged() {
        let before = feed.current
        var rng = SystemRandomNumberGenerator()
        var f = feed
        f.reconcile(env.smileai.shorts, fresh: env.smileai.freshShorts, using: &rng)
        guard f != feed else { return }
        feed = f
        players?.forgetFailures()
        if f.current == before { Task { await loadWindow() } }
    }

    private func ended(_ key: String) {
        guard key == current else { return }
        guard env.smileai.autoplayNext, let next = feed.next(), next != key else {
            players?.restart(key)
            return
        }
        withAnimation { feed.current = next }
    }

    private func moved() async {
        finishWatch()
        paused = false
        flipped = false
        await loadWindow()
        watchKey = current
        watchAccum = 0
        watchFrom = Date()
    }

    /// Previous one, current and the next two are loaded; the current one plays.
    private func loadWindow() async {
        guard let players, let i = feed.index else { return }
        let list = feed.order
        let keys = [i - 1, i, i + 1, i + 2].filter { list.indices.contains($0) }.map { list[$0] }
        let byKey = Dictionary(env.smileai.shorts.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // Already loaded by the look-ahead: it starts now, not after its neighbours.
        players.focus(current, paused: paused)
        await players.keep(keys.compactMap { byKey[$0] })
    }

    private func togglePause() {
        if let key = current, players?.failed.contains(key) == true {
            players?.forgetFailures(key)
            Task { await loadWindow() }
            return
        }
        paused.toggle()
        players?.focus(current, paused: paused)
        if paused {
            if let from = watchFrom { watchAccum += Date().timeIntervalSince(from) }
            watchFrom = nil
        } else {
            watchFrom = Date()
        }
    }

    private func toggleFill() {
        flipped.toggle()
    }

    /// A Short counts as watched after 3 seconds on screen while playing.
    private func finishWatch() {
        guard let key = watchKey else { return }
        let total = watchAccum + (watchFrom.map { Date().timeIntervalSince($0) } ?? 0)
        if total >= 3 { env.smileai.recordWatched(key, seconds: Int(total.rounded())) }
        watchKey = nil
        watchAccum = 0
        watchFrom = nil
    }

    /// A new random order of everything there is now, with another video on screen (a single Short restarts).
    private func reshuffle() {
        let before = feed.current
        var rng = SystemRandomNumberGenerator()
        var f = feed
        f.shuffle(env.smileai.shorts, using: &rng)
        feed = f
        if f.current == before, let key = before { players?.restart(key) }
    }

    private func deleteCurrent() {
        guard let key = current else { return }
        finishWatch()
        env.smileai.delete(key)
        players?.release(key)
        feed.remove(key)
    }
}

/// One Short: the video on black (vertical or screen-shaped videos fill the screen, the rest are letterboxed;
/// double-tap switches), spinner until it can play, a big play glyph when paused, file name and "i / n" at the bottom.
/// A single tap waits for the double tap to fail, so pausing and switching never both happen.
struct SmileShortPage: View {
    let media: SmileMedia
    let index: Int
    let total: Int
    let player: AVPlayer?
    let ready: Bool
    let failed: Bool
    let buffering: Bool
    let paused: Bool
    let videoSize: CGSize?
    /// The other way than automatic (double-tapped).
    let flipped: Bool
    let onTap: () -> Void
    let onDoubleTap: () -> Void
    /// The controls are hidden (pinched out): the name and "i / n" go too.
    let hidden: Bool
    /// Pinched out (true: hide the controls) or in (false: show them).
    let onPinch: (Bool) -> Void

    var body: some View {
        ZStack {
            Color.black
            if let player {
                GeometryReader { geo in
                    video(player, in: geo.size)
                }
                .ignoresSafeArea()
            }
            if failed {
                ContentUnavailableView("Can't play this video", systemImage: "exclamationmark.triangle",
                                       description: Text("Offline, or the file is not playable. Tap to try again."))
            } else if !ready || buffering {
                ProgressView().tint(.white).controlSize(.large)
            }
            if paused && ready {
                Image(systemName: "play.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(radius: 8)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(media.name).font(.footnote.weight(.semibold)).lineLimit(1)
                Text("\(index + 1) / \(total)").font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .shadow(radius: 4)
            .padding(.leading, 16)
            .padding(.trailing, 80)
            .padding(.bottom, 40)
            .opacity(hidden ? 0 : 1)
        }
        .contentShape(Rectangle())
        .gesture(taps)
        .simultaneousGesture(pinch)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Short \(index + 1) of \(total), \(media.name)")
        .accessibilityAction(named: paused ? "Play" : "Pause", onTap)
        .accessibilityAction(named: "Switch fill and fit", onDoubleTap)
        .accessibilityAction(named: hidden ? "Show controls" : "Hide controls") { onPinch(!hidden) }
    }

    private var taps: some Gesture {
        let double = TapGesture(count: 2).onEnded { onDoubleTap() }
        let single = TapGesture(count: 1).onEnded { onTap() }
        return double.exclusively(before: single)
    }

    /// Out hides the controls, in shows them; a pinch that barely moves does nothing.
    private var pinch: some Gesture {
        MagnifyGesture()
            .onEnded { v in
                if v.magnification > 1.1 { onPinch(true) } else if v.magnification < 0.9 { onPinch(false) }
            }
    }

    /// The layer always letterboxes; filling is a scale of that picture, so the switch animates as one transform.
    private func video(_ player: AVPlayer, in container: CGSize) -> some View {
        let v = videoSize ?? .zero
        let videoDims = (width: Double(v.width), height: Double(v.height))
        let box = (width: Double(container.width), height: Double(container.height))
        let fill = SmileVideoFit.autoFill(video: videoDims, container: box) != flipped
        let scale = fill ? SmileVideoFit.fillScale(video: videoDims, container: box) : 1
        return SmilePlayerLayerView(player: player)
            .scaleEffect(CGFloat(scale))
            .frame(width: container.width, height: container.height)
            .clipped()
            .animation(.smooth(duration: 0.35), value: flipped)
    }
}

/// AVPlayerLayer without controls (the feed is tap-to-pause only).
struct SmilePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.backgroundColor = .black
        v.playerLayer.videoGravity = .resizeAspect
        v.playerLayer.player = player
        return v
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}
