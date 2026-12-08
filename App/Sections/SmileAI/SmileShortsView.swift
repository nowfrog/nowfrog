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
    var muted = true {
        didSet { for p in players.values { p.isMuted = muted } }
    }
    @ObservationIgnored var onEnded: (@MainActor (String) -> Void)?
    @ObservationIgnored private var retried: Set<String> = []
    @ObservationIgnored private var media: [String: SmileMedia] = [:]
    @ObservationIgnored private var statusObservers: [String: NSKeyValueObservation] = [:]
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

    func release(_ key: String) {
        players[key]?.pause()
        players[key]?.replaceCurrentItem(with: nil)
        players[key] = nil
        ready.remove(key)
        statusObservers[key]?.invalidate()
        statusObservers[key] = nil
        if let token = endObservers.removeValue(forKey: key) { NotificationCenter.default.removeObserver(token) }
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

    nonisolated static func observeEnd(_ item: AVPlayerItem, _ handler: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }
}

/// Shorts (the web's Tiky): full-screen vertical pager, shuffled on every open with fresh uploads first, starts
/// muted, tap to pause, AP = autoplay next, shuffle, upload, favourite, share, save, delete.
struct SmileShortsView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var order: [SmileMedia] = []
    @State private var current: String?
    @State private var paused = false
    @State private var players: SmileShortsPlayers?
    @State private var showPicker = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var share: SmileSharedFile?
    @State private var confirmDelete = false
    @State private var watchKey: String?
    @State private var watchAccum: TimeInterval = 0
    @State private var watchFrom: Date?

    private var index: Int { order.firstIndex { $0.key == current } ?? 0 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if order.isEmpty {
                ContentUnavailableView("No Shorts", systemImage: "play.rectangle.on.rectangle",
                                       description: Text("Upload videos with the + button."))
            }
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(order.enumerated()), id: \.element.key) { i, m in
                        SmileShortPage(media: m, index: i, total: order.count, player: players?.players[m.key],
                                       ready: players?.ready.contains(m.key) ?? false,
                                       failed: players?.failed.contains(m.key) ?? false,
                                       paused: paused && m.key == current) {
                            togglePause()
                        }
                        .containerRelativeFrame([.horizontal, .vertical])
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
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
        .onChange(of: env.smileai.freshShorts) { _, _ in reshuffle() }
        .onChange(of: env.smileai.shorts.map(\.key)) { _, keys in
            let present = Set(keys)
            order.removeAll { !present.contains($0.key) }
        }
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
            if let m = order.first(where: { $0.key == current }) {
                let fav = env.smileai.isFavorite(m.key)
                side(fav ? "heart.fill" : "heart", fav ? "Remove favourite" : "Favourite", tint: fav ? SmilePalette.red : .white) {
                    env.smileai.toggleFavorite(m.key)
                }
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
            side("plus", "Upload videos") { showPicker = true }
            side(env.smileai.autoplayNext ? "forward.end.circle.fill" : "forward.end.circle", "Autoplay next",
                 tint: env.smileai.autoplayNext ? SmilePalette.purple : .white) {
                env.smileai.autoplayNext.toggle()
                env.smileai.savePrefs()
            }
            side("shuffle", "Shuffle") { reshuffle() }
            side(env.smileai.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", env.smileai.muted ? "Unmute" : "Mute") {
                env.smileai.muted.toggle()
                players?.muted = env.smileai.muted
            }
        }
        .padding(.trailing, 14)
        .padding(.bottom, 90)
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
        order = env.smileai.shortsOrder()
        current = order.first?.key
    }

    private func ended(_ key: String) {
        guard key == current else { return }
        if env.smileai.autoplayNext, !order.isEmpty {
            let next = (index + 1) % order.count
            if order[next].key == key { players?.restart(key) } else { withAnimation { current = order[next].key } }
        } else {
            players?.restart(key)
        }
    }

    private func moved() async {
        finishWatch()
        paused = false
        guard let players, !order.isEmpty else { return }
        let i = index
        let window = [i - 1, i, i + 1, i + 2].filter { order.indices.contains($0) }.map { order[$0] }
        await players.keep(window)
        players.focus(current, paused: paused)
        watchKey = current
        watchAccum = 0
        watchFrom = Date()
    }

    private func togglePause() {
        paused.toggle()
        players?.focus(current, paused: paused)
        if paused {
            if let from = watchFrom { watchAccum += Date().timeIntervalSince(from) }
            watchFrom = nil
        } else {
            watchFrom = Date()
        }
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

    private func reshuffle() {
        finishWatch()
        players?.releaseAll()
        order = env.smileai.shortsOrder()
        current = order.first?.key
    }

    private func deleteCurrent() {
        guard let key = current, let i = order.firstIndex(where: { $0.key == key }) else { return }
        finishWatch()
        env.smileai.delete(key)
        players?.release(key)
        order.remove(at: i)
        current = order.isEmpty ? nil : order[min(i, order.count - 1)].key
    }
}

/// One Short: the video full-bleed on black, spinner until it can play, a big play glyph when paused,
/// file name and "i / n" at the bottom.
struct SmileShortPage: View {
    let media: SmileMedia
    let index: Int
    let total: Int
    let player: AVPlayer?
    let ready: Bool
    let failed: Bool
    let paused: Bool
    let onTap: () -> Void

    var body: some View {
        ZStack {
            Color.black
            if let player { SmilePlayerLayerView(player: player) }
            if failed {
                ContentUnavailableView("Can't play this video", systemImage: "exclamationmark.triangle",
                                       description: Text("Offline, or the file is not playable."))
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
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Short \(index + 1) of \(total), \(media.name)")
        .accessibilityAction(named: paused ? "Play" : "Pause", onTap)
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
