import SwiftUI
import UIKit
import PencilKit
import NowfrogCore

/// PencilKit over the edited photo (the canvas exactly covers the fitted image), with the system tool picker shown
/// while it is on screen. The drawing travels as base64 `dataRepresentation()` with the canvas size it was made on;
/// a drawing made on a canvas of another size is scaled to this one. The canvas is light-styled so ink shows the
/// colour that is stored (and rendered), not its dark-mode inversion.
struct PhotoMarkupCanvas: UIViewRepresentable {
    /// base64 PKDrawing, nil = empty.
    let drawing: String?
    /// The canvas size `drawing` was made on.
    let savedSize: CGSize
    /// Bumped to give the canvas (and so the tool picker) the keyboard focus back, e.g. after a text alert.
    let focus: Int
    /// A new drawing (nil when empty) on a canvas of this size; `user` is false when it only followed a resize.
    let onChange: (String?, CGSize, Bool) -> Void
    /// The height the tool picker covers above the bottom safe area of the window (0 while it is hidden): the editor
    /// lifts its controls by that much, so the picker never covers them (as in Photos' Markup).
    let onObscured: (CGFloat) -> Void

    func makeUIView(context: Context) -> PhotoMarkupHostView {
        let host = PhotoMarkupHostView()
        let c = context.coordinator
        c.parent = self
        c.host = host
        c.focus = focus
        host.canvas.delegate = c
        host.onResize = { [weak c] old, new in c?.resized(from: old, to: new) }
        host.onWindow = { [weak c] in c?.showPicker() }
        return host
    }

    func updateUIView(_ host: PhotoMarkupHostView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if drawing != c.known { c.install(drawing, savedSize: savedSize) }
        if focus != c.focus {
            c.focus = focus
            if host.window != nil { host.canvas.becomeFirstResponder() }
        }
    }

    static func dismantleUIView(_ host: PhotoMarkupHostView, coordinator: Coordinator) {
        coordinator.picker.setVisible(false, forFirstResponder: host.canvas)
        coordinator.picker.removeObserver(host.canvas)
        coordinator.picker.removeObserver(coordinator)
        host.canvas.resignFirstResponder()
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: PhotoMarkupCanvas
        weak var host: PhotoMarkupHostView?
        let picker = PKToolPicker()
        /// The base64 the canvas holds (as last installed or reported).
        var known: String?
        var focus = 0
        private var size: CGSize = .zero
        private var ignore = false
        private var installedOnce = false
        private var lastObscured: CGFloat = -1

        init(parent: PhotoMarkupCanvas) {
            self.parent = parent
            super.init()
        }

        func showPicker() {
            guard let canvas = host?.canvas else { return }
            picker.colorUserInterfaceStyle = .light
            picker.addObserver(canvas)
            picker.addObserver(self)
            picker.setVisible(true, forFirstResponder: canvas)
            canvas.becomeFirstResponder()
            reportObscured()
            // The picker docks with an animation after the canvas becomes first responder; measure again once it is
            // there in case the observer call came before its final frame.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.reportObscured()
            }
        }

        /// Puts `base64` on the canvas, scaled from `savedSize` to the canvas size.
        func install(_ base64: String?, savedSize: CGSize) {
            known = base64
            guard let canvas = host?.canvas, size.width > 0, size.height > 0 else { return }
            installedOnce = true
            var d = PKDrawing()
            var scaled = false
            if let base64, let data = Data(base64Encoded: base64), let decoded = try? PKDrawing(data: data) {
                d = decoded
                if savedSize.width > 0, savedSize.height > 0,
                   abs(savedSize.width - size.width) > 0.5 || abs(savedSize.height - size.height) > 0.5 {
                    d = d.transformed(using: CGAffineTransform(scaleX: size.width / savedSize.width, y: size.height / savedSize.height))
                    scaled = true
                }
            }
            ignore = true
            canvas.drawing = d
            ignore = false
            if scaled { report(user: false) }
        }

        func resized(from old: CGSize, to new: CGSize) {
            size = new
            guard new.width > 0, new.height > 0 else { return }
            if !installedOnce || old.width <= 0 || old.height <= 0 {
                install(parent.drawing, savedSize: parent.savedSize)
                return
            }
            guard let canvas = host?.canvas, !canvas.drawing.strokes.isEmpty else { return }
            ignore = true
            canvas.drawing = canvas.drawing.transformed(using: CGAffineTransform(scaleX: new.width / old.width, y: new.height / old.height))
            ignore = false
            report(user: false)
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !ignore else { return }
            report(user: true)
        }

        private func report(user: Bool) {
            guard let canvas = host?.canvas else { return }
            let d = canvas.drawing
            let s = d.strokes.isEmpty ? nil : d.dataRepresentation().base64EncodedString()
            known = s
            let size = self.size
            // Not during a SwiftUI update.
            Task { @MainActor [weak self] in
                self?.parent.onChange(s, size, user)
            }
        }

        /// Measured against the window, not the canvas: `frameObscured(in:)` is the part of the given view's bounds the
        /// picker covers, and the canvas is only the photo's rectangle above the controls. Measured in the canvas, the
        /// picker over the controls (below the photo) reported nothing, so the controls stayed under it; and once they
        /// were lifted the canvas moved off the picker, which reported 0 again and dropped them back.
        func reportObscured() {
            guard let window = host?.canvas.window else { return }
            let r = picker.isVisible ? picker.frameObscured(in: window) : .null
            var h: CGFloat = 0
            if !r.isNull, !r.isEmpty {
                h = max(0, window.bounds.maxY - r.minY - window.safeAreaInsets.bottom)
            }
            guard h != lastObscured else { return }
            lastObscured = h
            Task { @MainActor [weak self] in
                self?.parent.onObscured(h)
            }
        }
    }
}

extension PhotoMarkupCanvas.Coordinator: @preconcurrency PKToolPickerObserver {
    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) {
        reportObscured()
    }

    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) {
        reportObscured()
    }
}

/// Holds the canvas and tells when its size changes and when it is in a window (the tool picker needs one).
final class PhotoMarkupHostView: UIView {
    let canvas = PKCanvasView()
    var onResize: ((CGSize, CGSize) -> Void)?
    var onWindow: (() -> Void)?
    private var lastSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.overrideUserInterfaceStyle = .light
        canvas.isScrollEnabled = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.tool = PKInkingTool(.pen, color: .systemYellow, width: 6)
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
        let s = bounds.size
        if s != lastSize {
            let old = lastSize
            lastSize = s
            onResize?(old, s)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onWindow?() }
    }
}

/// The text labels over the markup canvas: tap to select, double-tap to edit, drag to move, pinch to resize.
struct PhotoMarkupTextLayer: View {
    let texts: [PhotoMarkupText]
    /// The fitted image size in points.
    let size: CGSize
    @Binding var selected: String?
    let onMove: (String, CGPoint) -> Void
    let onScale: (String, Double) -> Void
    let onEdit: (String) -> Void

    @State private var dragging: (id: String, offset: CGSize)?
    @State private var pinching: (id: String, scale: CGFloat)?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(texts) { t in
                label(t)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func label(_ t: PhotoMarkupText) -> some View {
        let shorter = min(size.width, size.height)
        let scale = pinching?.id == t.id ? (pinching?.scale ?? 1) : 1
        let offset = dragging?.id == t.id ? (dragging?.offset ?? .zero) : .zero
        let c = PhotoEditRenderer.rgba(t.color)
        let isSelected = selected == t.id
        return Text(t.text.isEmpty ? " " : t.text)
            .font(.system(size: max(2, CGFloat(t.size) * shorter * scale), weight: .bold))
            .foregroundStyle(Color(.sRGB, red: Double(c.r), green: Double(c.g), blue: Double(c.b), opacity: Double(c.a)))
            .multilineTextAlignment(.center)
            .fixedSize()
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .padding(-6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onEdit(t.id) }
            .onTapGesture { selected = t.id }
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { g in
                        selected = t.id
                        dragging = (t.id, g.translation)
                    }
                    .onEnded { g in
                        dragging = nil
                        guard size.width > 0, size.height > 0 else { return }
                        let x = min(max(CGFloat(t.x) + g.translation.width / size.width, 0), 1)
                        let y = min(max(CGFloat(t.y) + g.translation.height / size.height, 0), 1)
                        onMove(t.id, CGPoint(x: x, y: y))
                    }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { g in pinching = (t.id, g.magnification) }
                    .onEnded { g in
                        pinching = nil
                        onScale(t.id, Double(g.magnification))
                    }
            )
            .accessibilityLabel("Text: \(t.text)")
            .accessibilityAddTraits(.isButton)
            .position(x: CGFloat(t.x) * size.width + offset.width, y: CGFloat(t.y) * size.height + offset.height)
    }
}
