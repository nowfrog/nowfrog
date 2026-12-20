import AVFoundation
import SwiftUI
import UIKit

extension View {
    func viewerGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        background(Color.black.opacity(0.5), in: shape).glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

func say(_ s: String) { print("PROOF \(s)"); fflush(stdout) }

@main struct ProofApp: App {
    @UIApplicationDelegateAdaptor(NowfrogAppDelegate.self) private var appDelegate
    @State private var video = PhotoVideoPlayback()
    var body: some Scene { WindowGroup { Root(video: video) } }
}

@MainActor enum Probe { static var chrome = true; static var player: AVPlayer?; static weak var cv: UICollectionView?; static var gone = 0 }

struct Root: View {
    let video: PhotoVideoPlayback
    @State private var chrome = true
    @Environment(\.verticalSizeClass) private var vertical
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Pager(video: video) { chrome.toggle(); Probe.chrome = chrome }.ignoresSafeArea()
            if chrome {
                VStack(spacing: 0) {
                    Text("1 May 2024").padding(12).viewerGlass(.capsule)
                    Spacer(minLength: 0)
                    if video.id != nil { PhotoVideoControls(video: video).padding(.horizontal, 16).padding(.bottom, 12) }
                    if vertical != .compact { Color.gray.frame(height: 44).padding(.bottom, 10) }
                    Text("toolbar").padding(12).viewerGlass(.capsule)
                }.foregroundStyle(.white)
            }
        }
        .environment(\.colorScheme, .dark).statusBarHidden(!chrome)
        .task { await drive() }
    }
    func turn(_ m: UIInterfaceOrientationMask) {
        for case let s as UIWindowScene in UIApplication.shared.connectedScenes { s.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { _ in } }
    }
    func scroll() -> PhotoZoomScrollView? {
        func look(_ v: UIView) -> PhotoZoomScrollView? { if let z = v as? PhotoZoomScrollView { return z }; return v.subviews.lazy.compactMap(look).first }
        return Probe.cv?.cellForItem(at: IndexPath(item: 500, section: 0)).flatMap(look)
    }
    func state(_ what: String) {
        let z = scroll(), film = (z?.content?.subviews.first as? PhotoFilmView)
        let rect = film.map { f in f.convert(f.layer.videoRect, to: nil).integral } ?? .zero
        say("\(what) | window=\(Probe.cv?.window?.bounds.size ?? .zero) bars=\(chrome) zoom=\(z?.zoomScale ?? -1) offset=\(z?.contentOffset ?? .zero) content=\(z?.contentSize ?? .zero) picture=\(rect) playing=\(video.playing) waiting=\(video.waiting) shown=\(video.time) t=\(Probe.player?.currentTime().seconds ?? -1) rate=\(Probe.player?.rate ?? -1) muted=\(Probe.player?.isMuted ?? false) gone=\(Probe.gone)")
    }
    func tap(_ n: Int) {
        guard let z = scroll(), let c = z.delegate as? ZoomableImage.Coordinator else { return say("no zoom view") }
        if n == 1 { c.singleTap() } else if let g = z.gestureRecognizers?.compactMap({ $0 as? UITapGestureRecognizer }).first(where: { $0.numberOfTapsRequired == 2 }) { c.doubleTap(g) }
    }
    func drive() async {
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        for _ in 0..<60 where video.id == nil { await wait(1) }
        await wait(6); state("1 playing, bars expected on"); say("shot1"); await wait(25)
        tap(1); await wait(2); state("2 one tap: bars off, still playing"); await wait(1)
        tap(1); await wait(2); state("3 one tap: bars on")
        tap(2); await wait(3); state("4 double tap: zoomed, playing"); say("shot2"); await wait(25)
        scroll()?.setContentOffset(CGPoint(x: 120, y: 300), animated: false); await wait(1); state("5 moved")
        tap(2); await wait(3); state("6 double tap: fitted")
        tap(2); await wait(2); turn(.landscapeRight); await wait(5); state("7 landscape: fitted, bars on"); say("shot3"); await wait(25)
        turn(.portrait); await wait(5); state("8 portrait")
        video.togglePlay(); await wait(2); state("9 paused"); let a = video.time; await wait(2); say("9b paused holds: \(abs(video.time - a) < 0.01)")
        video.scrubBegan(); for i in 0..<20 { video.scrub(to: 5 + Double(i)); await wait(0.05) }; video.scrubEnded(); await wait(3); state("10 scrubbed to 24, still paused")
        video.togglePlay(); await wait(3); state("11 playing on from 24")
        video.scrubBegan(); video.scrub(to: 28); video.scrubEnded(); await wait(6); state("12 reached the end (30): stopped")
        video.togglePlay(); await wait(3); state("13 play again: from the start")
        video.toggleMute(); await wait(1); state("14 sound toggled")
        video.ended("500"); await wait(1); state("15 closed"); say("done"); await wait(5); exit(0)
    }
}

struct Pager: UIViewRepresentable {
    let video: PhotoVideoPlayback; let onTap: () -> Void
    func makeUIView(context: Context) -> PagerView { PagerView(video: video, onTap: onTap) }
    func updateUIView(_ v: PagerView, context: Context) {}
}

final class PagerView: UIView, UICollectionViewDataSource {
    let layout = PhotoPagerLayout(), cv: UICollectionView, video: PhotoVideoPlayback, onTap: () -> Void
    init(video: PhotoVideoPlayback, onTap: @escaping () -> Void) {
        self.video = video; self.onTap = onTap
        cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        cv.contentInsetAdjustmentBehavior = .never; cv.isPrefetchingEnabled = false; cv.isPagingEnabled = true
        cv.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "c"); cv.dataSource = self
        Probe.cv = cv; addSubview(cv)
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
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: ip); let item = ip.item, video = video, onTap = onTap
        cell.contentConfiguration = UIHostingConfiguration {
            Page(item: item, video: video, onTap: onTap).id(item).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.trailing, 20).ignoresSafeArea()
        }.margins(.all, 0).background(Color.black)
        return cell
    }
}

struct Page: View {
    let item: Int; let video: PhotoVideoPlayback; let onTap: () -> Void
    @State private var player: AVPlayer?
    var body: some View {
        ZStack { ZoomableImage(image: nil, player: player, onTap: onTap) }
            .onDisappear { if item == 500 { Probe.gone += 1 } }
            .task {
                guard item == 500 else { return }
                try? await Task.sleep(for: .seconds(5))
                let p = AVPlayer(url: Bundle.main.url(forResource: "test", withExtension: "mp4")!)
                Probe.player = p; player = p
                video.began("500", player: p, range: 0...30); p.play()
                while !Task.isCancelled { video.update("500"); try? await Task.sleep(for: .milliseconds(100)) }
            }
    }
}
