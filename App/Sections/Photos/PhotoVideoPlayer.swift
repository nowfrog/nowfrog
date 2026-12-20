import AVKit
import SwiftUI
import UIKit

/// The system video player (controls, full screen, AirPlay) for a page of the viewer.
///
/// Not SwiftUI's `VideoPlayer`: the viewer's pages are collection view cells with a `UIHostingConfiguration`, which
/// can't host views built on a view controller. SwiftUI draws its "unsupported" placeholder in their place (a red
/// no-entry sign on yellow), and `VideoPlayer` is one of them. A plain UIView is allowed there, so this one holds an
/// `AVPlayerViewController` and makes it a child of the controller it finds around it once it is in a window.
struct PhotoVideoPlayer: UIViewRepresentable {
    let player: AVPlayer
    /// Room for the viewer's own bars: the player's controls stay clear of them, the picture still fills the page.
    var controlInsets: UIEdgeInsets = .zero

    func makeUIView(context: Context) -> PhotoVideoPlayerView {
        let v = PhotoVideoPlayerView()
        v.controller.player = player
        v.controller.additionalSafeAreaInsets = controlInsets
        return v
    }

    func updateUIView(_ v: PhotoVideoPlayerView, context: Context) {
        if v.controller.player !== player { v.controller.player = player }
        if v.controller.additionalSafeAreaInsets != controlInsets { v.controller.additionalSafeAreaInsets = controlInsets }
    }

    static func dismantleUIView(_ v: PhotoVideoPlayerView, coordinator: ()) { v.detach() }
}

final class PhotoVideoPlayerView: UIView {
    let controller = AVPlayerViewController()

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Leaving the window is not the end of the page (it may be behind the player's own full screen):
        // `detach` runs when SwiftUI removes the view.
        if window != nil { attach() }
    }

    private func attach() {
        var next: UIResponder? = self.next
        while let r = next, !(r is UIViewController) { next = r.next }
        guard let parent = next as? UIViewController, controller.parent !== parent else { return }
        detach()
        parent.addChild(controller)
        controller.view.frame = bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.backgroundColor = .black
        addSubview(controller.view)
        controller.didMove(toParent: parent)
    }

    func detach() {
        guard controller.parent != nil else { return }
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }
}
