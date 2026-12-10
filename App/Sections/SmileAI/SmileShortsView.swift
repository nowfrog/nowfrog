import SwiftUI
import AVFoundation
import PhotosUI
import NowfrogCore

/// The players of the Shorts feed: current + previous one + next two are loaded (the web's lookahead), every other
/// download is dropped. One automatic retry when a video fails (the web retried once with a cache-buster).
@MainActor @Observable
final class SmileShortsPlayers {
    private(set) var players: [String: AVPlayer] = [:]
    private(set) var ready: Set<String> = []
    private(set) var failed: Set<String> = []
    /// Each video's displayed size, once known (decides fill or fit).
    private(set) var sizes: [String: CGSize] = [:]
    var muted = true {
        didSet { for p in players.values { p.isMuted = muted } }
    }
    @ObservationIgnored var onEnded: (@MainActor (String) -> Void)?
    @ObservationIgnored private var retried: Set<String> = []
    @ObservationIgnored private var media: [String: SmileMedia] = [:]
    @ObservationIgnored private var statusObservers: [String: NSKeyValueObservation] = [:]
    @ObservationIgnored private var sizeObservers: [String: NSKeyValueObservation] = [:]
    @ObservationIgnored private var endObservers: [String: NSObjectProtocol] = [:]
    @ObservationIgnored private let loader: SmileMediaLoader

    init(loader: SmileMediaLoader) {
        self.loader = loader
    }

    func keep(_ window: [SmileMedia]) async {
        let keys = Set(window.map(\.key))
        for key in Array(players.keys) where !keys.contains(key) { release(key) }
        for m in window where players[m.key] == nil && !failed.contains(m.key) {
            media[m.key] = m
            await attach(m)
        }
    }

    private func attach(_ m: SmileMedia) async {
        guard let asset = await loader.asset(m) else {
            failed.insert(m.key)
            return
        }
        guard players[m.key] == nil else { return }
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = muted
        player.actionAtItemEnd = .none
        players[m.key] = player
        let key = m.key
        statusObservers[key] = Self.observeStatus(item) { [weak self] status in
            Task { @MainActor in self?.statusChanged(key, status) }
        }
        sizeObservers[key] = Self.observeSize(item) { [weak self] size in
            Task { @MainActor in self?.sizeChanged(key, size) }
        }
        endObservers[key] = Self.observeEnd(item) { [weak self] in
            self?.onEnded?(key)
        }
    }

    private func statusChanged(_ key: String, _ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay:
            ready.insert(key)
        case .failed:
            release(key)
            if retried.insert(key).inserted, let m = media[key] {
                Task { await attach(m) }
            } else {
                failed.insert(key)
            }
        default:
            break
        }
    }

    private func sizeChanged(_ key: String, _ size: CGSize) {
        guard size.width > 0, size.height > 0, players[key] != nil, sizes[key] != size else { return }
        sizes[key] = size
    }

    func release(_ key: String) {
        players[key]?.pause()
        players[key]?.replaceCurrentItem(with: nil)
        players[key] = nil
        ready.remove(key)
        statusObservers[key]?.invalidate()
        statusObservers[key] = nil
        sizeObservers[key]?.invalidate()
        sizeObservers[key] = nil
        if let token = endObservers.removeValue(forKey: key) { NotificationCenter.default.removeObserver(token) }
    }

    /// Gives videos that failed (offline, not uploaded yet) a new chance: after a sync, or on tap.
    func forgetFailures(_ key: String? = nil) {
        if let key {
            failed.remove(key)
            retried.remove(key)
        } else {
            failed.removeAll()
            retried.removeAll()
        }
    }

    func releaseAll() {
        for key in Array(players.keys) { release(key) }
    }

    /// Plays `key` (unless paused) and pauses every other player.
    func focus(_ key: String?, paused: Bool) {
        for (k, p) in players {
            if k == key && !paused { p.play() } else { p.pause() }
        }
    }

    func restart(_ key: String) {
        guard let p = players[key] else { return }
        p.seek(to: .zero)
        p.play()
    }

    // Formed outside the main actor: KVO and NotificationCenter call these on their own threads/queues.
    nonisolated static func observeStatus(_ item: AVPlayerItem,
                                          _ onChange: @escaping @Sendable (AVPlayerItem.Status) -> Void) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { item, _ in onChange(item.status) }
    }

    nonisolated static func observeSize(_ item: AVPlayerItem,
                                        _ onChange: @escaping @Sendable (CGSize) -> Void) -> NSKeyValueObservation {
        item.observe(\.presentationSize, options: [.initial, .new]) { item, _ in onChange(item.presentationSize) }
    }

    nonisolated static func observeEnd(_ item: AVPlayerItem, _ handler: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}

/// Shorts (the web's Tiky): full-screen vertical pager, shuffled on every open with fresh uploads first, starts
/// muted, tap to pause, double-tap to switch fill / fit, AP = autoplay next, shuffle, upload, share, save, delete.
/// The order lives in `SmileShortsFeed` and follows every change of the store's list (uploads, renames, deletes, pulls).
struct SmileShortsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var feed = SmileShortsFeed()
    @State private var paused = false
    /// Double-tap: the current video shows the other way (fill ↔ fit). Back to automatic on the next video.
    @State private var flipped = false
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
        .overlay(alignment: .top) { topBar }
        .overlay(alignment: .bottomTrailing) { sideBar }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear(perform: open)
        .onDisappear {
            finishWatch()
            players?.releaseAll()
        }
        .task(id: current) { await moved() }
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
                              paused: paused && isCurrent,
                              videoSize: players?.sizes[m.key],
                              flipped: flipped && isCurrent,
                              onTap: togglePause,
                              onDoubleTap: toggleFill)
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
        await players.keep(keys.compactMap { byKey[$0] })
        players.focus(current, paused: paused)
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
    let paused: Bool
    let videoSize: CGSize?
    /// The other way than automatic (double-tapped).
    let flipped: Bool
    let onTap: () -> Void
    let onDoubleTap: () -> Void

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
            } else if !ready {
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
        }
        .contentShape(Rectangle())
        .gesture(taps)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Short \(index + 1) of \(total), \(media.name)")
        .accessibilityAction(named: paused ? "Play" : "Pause", onTap)
        .accessibilityAction(named: "Switch fill and fit", onDoubleTap)
    }

    private var taps: some Gesture {
        let double = TapGesture(count: 2).onEnded { onDoubleTap() }
        let single = TapGesture(count: 1).onEnded { onTap() }
        return double.exclusively(before: single)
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
