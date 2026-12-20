import AVKit
import SwiftUI
import UIKit

@main struct ProofApp: App {
    var body: some Scene { WindowGroup { Pager().ignoresSafeArea() } }
}

/// Three cells like the viewer's: SwiftUI's VideoPlayer, ours, ours with a paging-sized frame.
struct Pager: UIViewRepresentable {
    func makeUIView(context: Context) -> UICollectionView {
        let l = UICollectionViewFlowLayout()
        l.minimumLineSpacing = 12
        let b = UIScreen.main.bounds
        l.itemSize = CGSize(width: b.width, height: b.height / 2 - 6)
        let cv = UICollectionView(frame: .zero, collectionViewLayout: l)
        cv.backgroundColor = .darkGray
        cv.contentInsetAdjustmentBehavior = .never
        cv.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "c")
        cv.dataSource = context.coordinator
        return cv
    }
    func updateUIView(_ v: UICollectionView, context: Context) {}
    func makeCoordinator() -> C { C() }

    @MainActor final class C: NSObject, UICollectionViewDataSource {
        func collectionView(_ cv: UICollectionView, numberOfItemsInSection s: Int) -> Int { 2 }
        func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "c", for: ip)
            let old = ip.item == 0
            cell.contentConfiguration = UIHostingConfiguration {
                Page(old: old).frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
            }.margins(.all, 0).background(Color.black)
            return cell
        }
    }
}

struct Page: View {
    let old: Bool
    @State private var player: AVPlayer?
    var body: some View {
        ZStack {
            if let player {
                if old { VideoPlayer(player: player).onAppear { player.play() } }
                else { PhotoVideoPlayer(player: player).onAppear { player.play() }.onDisappear { player.pause() } }
            } else { ProgressView() }
        }
        .task {
            try? await Task.sleep(for: .seconds(1))
            player = AVPlayer(url: Bundle.main.url(forResource: "test", withExtension: "mp4")!)
            player?.isMuted = true
            try? await Task.sleep(for: .seconds(6))
            print("PROOF old=\(old) time=\(player?.currentTime().seconds ?? -1)")
        }
    }
}
