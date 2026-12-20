import AVFoundation
import SwiftUI
import UIKit

/// A UIScrollView around an image: pinch to zoom, double-tap to zoom in/out, single tap to hide the controls. A video
/// plays over its image in the same scroll view, so it zooms, pans and takes taps exactly like a photo.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage?
    var player: AVPlayer?
    var onTap: () -> Void = {}
    /// A pinch that closes the photo (pinched in well below its fitted size).
    var onPinchClose: (() -> Void)?

    func makeUIView(context: Context) -> UIScrollView {
        let sv = PhotoZoomScrollView()
        sv.delegate = context.coordinator
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 6
        sv.showsHorizontalScrollIndicator = false
        sv.showsVerticalScrollIndicator = false
        sv.contentInsetAdjustmentBehavior = .never
        sv.alwaysBounceVertical = false
        sv.alwaysBounceHorizontal = false
        sv.backgroundColor = .black
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.frame = sv.bounds
        iv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sv.addSubview(iv)
        sv.content = iv
        context.coordinator.imageView = iv
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        sv.addGestureRecognizer(double)
        let single = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.singleTap))
        single.require(toFail: double)
        sv.addGestureRecognizer(single)
        return sv
    }

    func updateUIView(_ sv: UIScrollView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onPinchClose = onPinchClose
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
        }
        context.coordinator.show(player)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        private var film: PhotoFilmView?
        var onTap: () -> Void
        var onPinchClose: (() -> Void)?
        private var pinchStart: CGFloat = 1
        private var pinchLowest: CGFloat = 1

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        /// The video's picture fills the image view it lies on (the zoomed view), so it scales and moves with it.
        func show(_ player: AVPlayer?) {
            guard let player, let imageView else {
                film?.layer.player = nil
                film?.removeFromSuperview()
                film = nil
                return
            }
            if film == nil {
                let v = PhotoFilmView(frame: imageView.bounds)
                v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                v.isUserInteractionEnabled = false
                imageView.addSubview(v)
                film = v
            }
            if film?.layer.player !== player { film?.layer.player = player }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        // Pinch in from the fitted size (the scroll view rubber-bands below its minimum): close, as in Photos.
        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            pinchStart = scrollView.zoomScale
            pinchLowest = scrollView.zoomScale
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            if scrollView.isZooming { pinchLowest = min(pinchLowest, scrollView.zoomScale) }
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            let fitted = scrollView.minimumZoomScale
            if pinchStart <= fitted + 0.01, pinchLowest < fitted * 0.75 { onPinchClose?() }
            pinchLowest = scrollView.zoomScale
        }

        @objc func singleTap() { onTap() }

        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let sv = g.view as? UIScrollView else { return }
            if sv.zoomScale > 1 {
                sv.setZoomScale(1, animated: true)
            } else {
                let p = g.location(in: imageView)
                let size = CGSize(width: sv.bounds.width / 2.5, height: sv.bounds.height / 2.5)
                sv.zoom(to: CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}

/// Back to the fitted size when the page changes size (the phone turned): a zoom kept across it would show a corner.
final class PhotoZoomScrollView: UIScrollView {
    weak var content: UIView?
    private var fitted: CGSize = .zero

    override func layoutSubviews() {
        if bounds.size != fitted {
            fitted = bounds.size
            if zoomScale != minimumZoomScale { setZoomScale(minimumZoomScale, animated: false) }
            contentOffset = .zero
            content?.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
        super.layoutSubviews()
    }
}

/// A view whose layer is the player's picture.
final class PhotoFilmView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    override var layer: AVPlayerLayer { super.layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
