import AVKit
import SwiftUI
import UIKit

@main struct ProofApp: App {
    @UIApplicationDelegateAdaptor(NowfrogAppDelegate.self) private var appDelegate
    @State private var video = PhotoVideoPlayback()
    @Environment(\.verticalSizeClass) private var vertical
    var body: some Scene {
        WindowGroup { Root(video: video) }
    }
}

/// The viewer's structure: pager under bars shown only when paused and upright.
struct Root: View {
    let video: PhotoVideoPlayback
    @Environment(\.verticalSizeClass) private var vertical
    var body: some View {
        ZStack {
            Pager(video: video).ignoresSafeArea()
            if video.id == nil || (!video.playing && vertical != .compact) {
                VStack { Text("TOP BAR"); Spacer(); Text("BOTTOM BAR") }.font(.largeTitle).foregroundStyle(.white).background(.red)
                    .onAppear { Probe.bars = true }.onDisappear { Probe.bars = false }
            }
        }
        .task { await drive() }
    }
    func turn(_ m: UIInterfaceOrientationMask) {
        for case let s as UIWindowScene in UIApplication.shared.connectedScenes {
            s.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { say("geometry refused: \($0.localizedDescription)") }
        }
    }
    func state(_ what: String) {
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let land = scene?.effectiveGeometry.interfaceOrientation.isLandscape ?? false
        let cv = Probe.cv, page = cv.map { Int((($0.contentOffset.x) / max($0.bounds.width, 1)).rounded()) } ?? -1
        let cells = cv?.indexPathsForVisibleItems.map(\.item).sorted() ?? []
        var films: [String] = []
        func look(_ l: CALayer) {
            if let f = l as? AVPlayerLayer, let w = cv?.window { films.append("\(w.layer.convert(f.bounds, from: f).integral) picture \(f.videoRect.integral)") }
            l.sublayers?.forEach(look)
        }
        if let w = cv?.window { look(w.layer) }
        say("\(what) | landscape=\(land) window=\(cv?.window?.bounds.size ?? .zero) bars=\(Probe.bars) page=\(page) cells=\(cells) id=\(video.id ?? "-") playing=\(video.playing) t=\(Probe.player?.currentTime().seconds ?? -1) gone=\(Probe.gone) film=\(films)")
    }
    func drive() async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        await wait(4); turn(.landscapeRight); await wait(3); state("before video, landscape asked")
        turn(.portrait); await wait(8); state("1 portrait playing"); await wait(6)
        turn(.landscapeRight); await wait(4); state("2 landscape playing"); await wait(40); state("2b landscape still playing")
        turn(.portrait); await wait(3); state("3 portrait again"); Probe.player?.pause(); await wait(3); state("4 paused"); await wait(6)
        Probe.player?.play(); await wait(1); turn(.landscapeRight); await wait(3); state("5 landscape"); video.ended("500"); await wait(3); state("6 ended")
        say("done"); exit(0)
    }
}

@MainActor enum Probe {
    static var player: AVPlayer?; static var gone = 0; static var bars = false; static weak var cv: UICollectionView?
}

/// Flushed at once: stdout goes to a file here, and a killed app would lose what is still in the buffer.
func say(_ s: String) { print("PROOF \(s)"); fflush(stdout) }

struct Pager: UIViewRepresentable {
    let video: PhotoVideoPlayback
    func makeUIView(context: Context) -> PagerView { PagerView(video: video) }
    func updateUIView(_ v: PagerView, context: Context) {}
}

final class PagerView: UIView, UICollectionViewDataSource {
    let layout = PhotoPagerLayout()
    let cv: UICollectionView
    let video: PhotoVideoPlayback
    init(video: PhotoVideoPlayback) {
        self.video = video
        cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        cv.contentInsetAdjustmentBehavior = .never
        cv.isPrefetchingEnabled = false
        cv.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "c")
        cv.dataSource = self
        Probe.cv = cv
        addSubview(cv)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let f = CGRect(x: 0, y: 0, width: bounds.width + 20, height: bounds.height)
        guard cv.frame != f else { return }
        layout.resize(cv, to: f, page: 500)
    }
    func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { 1000 }
    func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: ip)
        let item = ip.item, video = video
        cell.contentConfiguration = UIHostingConfiguration {
            Page(item: item, video: video).id(item).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.trailing, 20).ignoresSafeArea()
        }.margins(.all, 0).background(Color.black)
        return cell
    }
}

struct Page: View {
    let item: Int
    let video: PhotoVideoPlayback
    @State private var player: AVPlayer?
    var body: some View {
        ZStack {
            if let player {
                PhotoVideoPlayer(player: player).onAppear { player.play() }.onDisappear { player.pause(); Probe.gone += 1 }
            } else { Text("page \(item)").foregroundStyle(.white) }
        }
        .task {
            guard item == 500 else { return }
            try? await Task.sleep(for: .seconds(9))
            let p = AVPlayer(url: Bundle.main.url(forResource: "test", withExtension: "mp4")!)
            p.isMuted = true
            Probe.player = p; player = p
            video.began("500")
            while !Task.isCancelled {
                video.update("500", running: p.timeControlStatus != .paused)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}
