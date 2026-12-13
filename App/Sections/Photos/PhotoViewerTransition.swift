import SwiftUI
import UIKit
import os

/// The viewer as a UIKit grid presents it, opened and closed the way Photos does it.
///
/// It is presented without a UIKit transition (`overFullScreen`, not animated), so it is on screen and takes touches
/// from the first frame. The zoom happens inside it: the photo flies from its grid cell to the screen over a fading
/// black backdrop, and the pull-down is our own pan, which may start at any moment (during the opening zoom too):
/// the photo follows the finger and shrinks, the grid shows through, and on release it lands back in its cell or
/// springs back. Pinch in, the Back button and the routes out of Info close the same way.
///
/// Why not the system zoom transition (`preferredTransition = .zoom`, used until now): its interactive dismissal
/// only starts once UIKit considers the modal presentation finished. Until then (the zoom's spring settling, started
/// after the viewer's first SwiftUI layout and delayed further by the work of opening) the pull-down was refused,
/// which is the 1–2 s Andrea saw.
final class PhotoViewerController: UIViewController, UIGestureRecognizerDelegate {
    let context: PhotoViewerContext
    /// The grid cell of the photo on screen, scrolled into view (nil when it is not in the grid).
    private let source: () -> UIView?
    /// What the flying photo shows before the page has an image (the cell's own decode).
    private let startImage: UIImage?
    var onDismissed: (() -> Void)?
    var openSignpost: OSSignpostIntervalState?

    private let content: UIHostingController<AnyView>
    private let backdrop = UIView()
    private let flyer = UIImageView()
    private var pan: UIPanGestureRecognizer!
    private var opening: UIViewPropertyAnimator?
    private var opened = false
    private var closing = false
    private var hiddenSource: UIView?
    private var dragFrom: CGRect = .zero
    private var dragBackdrop: CGFloat = 1

    init(context: PhotoViewerContext, startImage: UIImage?, source: @escaping () -> UIView?) {
        self.context = context
        self.startImage = startImage
        self.source = source
        content = UIHostingController(rootView: AnyView(EmptyView()))
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setRoot(_ view: AnyView) { content.rootView = view }

    override var childForStatusBarHidden: UIViewController? { content }
    override var childForStatusBarStyle: UIViewController? { content }
    override var childForHomeIndicatorAutoHidden: UIViewController? { content }
    override var childForScreenEdgesDeferringSystemGestures: UIViewController? { content }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        backdrop.backgroundColor = .black
        backdrop.alpha = 0
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)

        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        content.view.backgroundColor = .black
        content.view.alpha = 0
        view.addSubview(content.view)
        content.didMove(toParent: self)

        flyer.contentMode = .scaleAspectFill
        flyer.clipsToBounds = true
        flyer.isHidden = true
        view.addSubview(flyer)

        pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard !opened, opening == nil else { return }
        open()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let s = openSignpost { photoSignposter.endInterval("viewer.open", s) }
        openSignpost = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { onDismissed?() }
    }

    // MARK: Geometry

    /// Where the photo sits on screen (aspect fit), from the image's own size when there is one.
    private func photoRect(for image: UIImage?) -> CGRect {
        if let image, image.size.width > 0, image.size.height > 0 {
            return PhotoViewerContext.fit(aspect: image.size.width / image.size.height, in: view.bounds)
        }
        return context.photoRect(in: view.bounds)
    }

    /// The source cell's frame here, hiding the cell meanwhile (the flying photo stands in for it).
    private func sourceFrame() -> CGRect? {
        let cell = hiddenSource ?? source()
        guard let cell, cell.window != nil else { return nil }
        if hiddenSource == nil {
            cell.alpha = 0
            hiddenSource = cell
        }
        return cell.convert(cell.bounds, to: view)
    }

    private func showSource() {
        hiddenSource?.alpha = 1
        hiddenSource = nil
    }

    // MARK: Open

    private func open() {
        let target = photoRect(for: startImage)
        guard let image = startImage else {
            // Nothing to fly: fade in.
            opened = true
            UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction]) {
                self.backdrop.alpha = 1
                self.content.view.alpha = 1
            }
            return
        }
        flyer.image = image
        flyer.isHidden = false
        if let from = sourceFrame() {
            flyer.frame = from
            flyer.alpha = 1
        } else {
            flyer.frame = target.insetBy(dx: target.width * 0.08, dy: target.height * 0.08)
            flyer.alpha = 0
        }
        let a = UIViewPropertyAnimator(duration: 0.36, dampingRatio: 0.9) {
            self.flyer.frame = target
            self.flyer.alpha = 1
            self.backdrop.alpha = 1
        }
        a.isUserInteractionEnabled = true
        a.addCompletion { [weak self] position in
            guard position == .end else { return }
            self?.didOpen()
        }
        opening = a
        a.startAnimation()
    }

    private func didOpen() {
        opening = nil
        opened = true
        showSource()
        UIView.animate(withDuration: 0.12, delay: 0, options: [.allowUserInteraction]) {
            self.content.view.alpha = 1
        } completion: { _ in
            if !self.isDragging { self.flyer.isHidden = true }
        }
    }

    // MARK: Pull down

    private var isDragging: Bool { pan.state == .began || pan.state == .changed }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan, !closing, presentedViewController == nil, context.canDismiss else { return false }
        let v = pan.velocity(in: view)
        return v.y > 0 && v.y > abs(v.x)
    }

    /// Only drags that start on the photo (or anywhere while the viewer is still zooming in), not on the bars or the strip.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let v = touch.view, v.isDescendant(of: content.view), content.view.alpha > 0.01 else { return true }
        guard let pager = context.pager else { return false }
        return v.isDescendant(of: pager)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            beginDrag()
        case .changed:
            let t = g.translation(in: view)
            let progress = min(1, max(0, t.y / max(1, view.bounds.height * 0.6)))
            let scale = 1 - 0.45 * progress
            let w = dragFrom.width * scale, h = dragFrom.height * scale
            flyer.frame = CGRect(x: dragFrom.midX + t.x - w / 2, y: dragFrom.midY + t.y - h / 2, width: w, height: h)
            backdrop.alpha = dragBackdrop * (1 - progress)
        case .ended, .cancelled, .failed:
            let v = g.velocity(in: view), t = g.translation(in: view)
            if g.state == .ended && (v.y > 500 || (t.y > 90 && v.y > -150)) {
                finishClose(velocity: v)
            } else {
                cancelDrag(velocity: v)
            }
        default:
            break
        }
    }

    private func beginDrag() {
        opened = true
        context.pager?.stopPaging()
        if let a = opening {
            // Grabbed while zooming in: carry on from where the photo is now.
            a.stopAnimation(true)
            opening = nil
        } else {
            let image = context.pager?.currentImage ?? context.thumbnail
            flyer.image = image
            flyer.frame = photoRect(for: image)
            flyer.alpha = 1
            flyer.isHidden = false
        }
        dragFrom = flyer.frame
        dragBackdrop = backdrop.alpha
        content.view.alpha = 0
        _ = sourceFrame()
    }

    private func cancelDrag(velocity: CGPoint) {
        let target = photoRect(for: flyer.image)
        UIView.animate(springDuration: 0.35, bounce: 0.1, initialSpringVelocity: 0, delay: 0, options: [.allowUserInteraction]) {
            self.flyer.frame = target
            self.backdrop.alpha = 1
        } completion: { _ in
            guard !self.isDragging, !self.closing else { return }
            self.opened = true
            self.content.view.alpha = 1
            self.flyer.isHidden = true
            self.showSource()
        }
    }

    // MARK: Close

    /// Zooms the photo back into its grid cell (or fades it when the cell is gone), then dismisses; `then` runs after.
    func close(then: (() -> Void)? = nil) {
        guard !closing else { return }
        if presentedViewController != nil {
            // Info (or an alert) is still up, maybe already closing: wait for it, then zoom out.
            Task { @MainActor [weak self] in
                for _ in 0..<30 {
                    guard let self, self.presentedViewController != nil else { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard let self else { return }
                if self.presentedViewController != nil {
                    self.dismiss(animated: false) { self.close(then: then) }
                } else {
                    self.close(then: then)
                }
            }
            return
        }
        opening?.stopAnimation(true)
        opening = nil
        if flyer.isHidden {
            let image = context.pager?.currentImage ?? context.thumbnail
            flyer.image = image
            flyer.frame = photoRect(for: image)
            flyer.alpha = 1
            flyer.isHidden = image == nil
        }
        content.view.alpha = 0
        finishClose(velocity: .zero, then: then)
    }

    private func finishClose(velocity: CGPoint, then: (() -> Void)? = nil) {
        closing = true
        context.pager?.stopPaging()
        let end = sourceFrame()
        let from = flyer.frame
        // The release velocity, relative to the distance left, so the photo keeps the finger's speed.
        let dy = (end?.midY ?? from.midY) - from.midY
        let speed = abs(dy) > 1 ? min(8, max(0, velocity.y / dy)) : 0
        UIView.animate(springDuration: 0.38, bounce: 0, initialSpringVelocity: speed, delay: 0, options: []) {
            if let end {
                self.flyer.frame = end
            } else {
                self.flyer.frame = from.insetBy(dx: from.width * 0.15, dy: from.height * 0.15)
                self.flyer.alpha = 0
            }
            self.backdrop.alpha = 0
        } completion: { _ in
            self.showSource()
            self.flyer.isHidden = true
            self.dismiss(animated: false) { then?() }
        }
    }
}
