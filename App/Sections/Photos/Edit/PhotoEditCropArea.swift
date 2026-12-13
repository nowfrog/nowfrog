import SwiftUI
import NowfrogCore

/// The crop aspects offered (stored in `PhotoEditRecipe.aspect`).
enum PhotoCropAspect {
    static let all: [(key: String, title: String)] = [
        ("freeform", "Freeform"), ("original", "Original"), ("square", "Square"),
        ("16:9", "16:9"), ("9:16", "9:16"), ("4:3", "4:3"), ("3:4", "3:4"),
        ("5:4", "5:4"), ("4:5", "4:5"), ("3:2", "3:2"), ("2:3", "2:3"),
    ]

    /// Width / height in pixels; nil = freeform. `original` is the photo's own (`imageAspect`).
    static func ratio(_ key: String?, imageAspect: CGFloat) -> CGFloat? {
        guard let key, key != "freeform" else { return nil }
        if key == "original" { return imageAspect > 0 ? imageAspect : nil }
        if key == "square" { return 1 }
        let parts = key.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return CGFloat(parts[0] / parts[1])
    }

    /// The same aspect turned a quarter (4:3 → 3:4).
    static func turned(_ key: String?) -> String? {
        guard let key else { return nil }
        let parts = key.split(separator: ":")
        guard parts.count == 2 else { return key }
        return "\(parts[1]):\(parts[0])"
    }

    /// The largest rectangle of `ratio` (pixels) inside an image of `imageAspect`, centred on `around`'s centre.
    static func fit(ratio: CGFloat, imageAspect: CGFloat, around: PhotoEditRect) -> PhotoEditRect {
        // In fractions w/h = ratio / imageAspect.
        let f = Double(ratio / max(imageAspect, 0.0001))
        let w = f <= 1 ? f : 1
        let h = f <= 1 ? 1 : 1 / f
        let cx = around.x + around.w / 2, cy = around.y + around.h / 2
        return PhotoEditRect(x: cx - w / 2, y: cy - h / 2, w: w, h: h).clamped
    }
}

/// Which side(s) of the crop rectangle a handle moves.
private struct CropHandle: Hashable {
    var left = false, right = false, top = false, bottom = false
    var isCorner: Bool { (left || right) && (top || bottom) }

    static let all: [CropHandle] = [
        CropHandle(left: true, top: true), CropHandle(right: true, top: true),
        CropHandle(left: true, bottom: true), CropHandle(right: true, bottom: true),
        CropHandle(left: true), CropHandle(right: true), CropHandle(top: true), CropHandle(bottom: true),
    ]
}

/// The Crop tab's image (the photo after turn, flip, straighten and perspective) with the crop rectangle over it:
/// outside dimmed, corner and edge handles, drag inside to move, the rule-of-thirds grid while dragging (a finer one
/// while straightening). The rectangle keeps `ratio` when set.
struct PhotoEditCropArea: View {
    let image: UIImage?
    @Binding var crop: PhotoEditRect
    let ratio: CGFloat?
    let straightening: Bool
    let onCommit: () -> Void

    @State private var startRect: CGRect?
    private let minSide: CGFloat = 44

    var body: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size).insetBy(dx: 28, dy: 22)
            if let image {
                let frame = PhotoEditGeometry.fit(image.size, in: bounds)
                let rect = viewRect(crop, in: frame)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                    Path { p in
                        p.addRect(frame)
                        p.addRect(rect)
                    }
                    .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    grid(rect)
                        .allowsHitTesting(false)
                    border(rect)
                        .allowsHitTesting(false)
                    // Move: inside the rectangle.
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: max(rect.width - 44, 1), height: max(rect.height - 44, 1))
                        .gesture(drag(nil, rect: rect, frame: frame))
                        .position(x: rect.midX, y: rect.midY)
                    ForEach(CropHandle.all, id: \.self) { h in
                        let hit = handleRect(h, rect)
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: hit.width, height: hit.height)
                            .gesture(drag(h, rect: rect, frame: frame))
                            .position(x: hit.midX, y: hit.midY)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: startRect == nil)
            } else {
                ProgressView().tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func viewRect(_ c: PhotoEditRect, in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + CGFloat(c.x) * frame.width, y: frame.minY + CGFloat(c.y) * frame.height,
               width: CGFloat(c.w) * frame.width, height: CGFloat(c.h) * frame.height)
    }

    private func fractions(_ r: CGRect, in frame: CGRect) -> PhotoEditRect {
        guard frame.width > 0, frame.height > 0 else { return .full }
        return PhotoEditRect(x: Double((r.minX - frame.minX) / frame.width), y: Double((r.minY - frame.minY) / frame.height),
                             w: Double(r.width / frame.width), h: Double(r.height / frame.height)).clamped
    }

    private func handleRect(_ h: CropHandle, _ r: CGRect) -> CGRect {
        let t: CGFloat = 44
        if h.isCorner {
            return CGRect(x: (h.left ? r.minX : r.maxX) - t / 2, y: (h.top ? r.minY : r.maxY) - t / 2, width: t, height: t)
        }
        if h.left || h.right {
            return CGRect(x: (h.left ? r.minX : r.maxX) - t / 2, y: r.minY + t / 2, width: t, height: max(r.height - t, 1))
        }
        return CGRect(x: r.minX + t / 2, y: (h.top ? r.minY : r.maxY) - t / 2, width: max(r.width - t, 1), height: t)
    }

    private func drag(_ handle: CropHandle?, rect: CGRect, frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { g in
                if startRect == nil { startRect = rect }
                guard let start = startRect else { return }
                let r: CGRect
                if let handle {
                    r = resized(start, handle, by: g.translation, in: frame)
                } else {
                    var m = start.offsetBy(dx: g.translation.width, dy: g.translation.height)
                    m.origin.x = min(max(m.minX, frame.minX), frame.maxX - m.width)
                    m.origin.y = min(max(m.minY, frame.minY), frame.maxY - m.height)
                    r = m
                }
                crop = fractions(r, in: frame)
            }
            .onEnded { _ in
                startRect = nil
                onCommit()
            }
    }

    private func resized(_ s: CGRect, _ h: CropHandle, by t: CGSize, in b: CGRect) -> CGRect {
        let minS = min(minSide, b.width, b.height)
        guard let ratio, ratio > 0 else {
            var minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
            if h.left { minX = min(max(s.minX + t.width, b.minX), s.maxX - minS) }
            if h.right { maxX = max(min(s.maxX + t.width, b.maxX), s.minX + minS) }
            if h.top { minY = min(max(s.minY + t.height, b.minY), s.maxY - minS) }
            if h.bottom { maxY = max(min(s.maxY + t.height, b.maxY), s.minY + minS) }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        if h.isCorner {
            // The opposite corner stays put.
            let ax = h.left ? s.maxX : s.minX, ay = h.top ? s.maxY : s.minY
            let propW = h.left ? s.width - t.width : s.width + t.width
            let propH = h.top ? s.height - t.height : s.height + t.height
            var w = max(propW, propH * ratio)
            let maxW = h.left ? ax - b.minX : b.maxX - ax
            let maxH = h.top ? ay - b.minY : b.maxY - ay
            w = min(w, maxW, maxH * ratio)
            w = max(w, minS * max(ratio, 1))
            w = min(w, maxW, maxH * ratio)
            let hh = w / ratio
            return CGRect(x: h.left ? ax - w : ax, y: h.top ? ay - hh : ay, width: w, height: hh)
        }
        if h.left || h.right {
            // The opposite edge stays, the height follows about the centre.
            let ax = h.left ? s.maxX : s.minX
            var w = h.left ? s.width - t.width : s.width + t.width
            let maxW = h.left ? ax - b.minX : b.maxX - ax
            let maxH = 2 * min(s.midY - b.minY, b.maxY - s.midY)
            w = min(max(w, minS * max(ratio, 1)), maxW, maxH * ratio)
            let hh = w / ratio
            return CGRect(x: h.left ? ax - w : ax, y: s.midY - hh / 2, width: w, height: hh)
        }
        let ay = h.top ? s.maxY : s.minY
        var hh = h.top ? s.height - t.height : s.height + t.height
        let maxH = h.top ? ay - b.minY : b.maxY - ay
        let maxW = 2 * min(s.midX - b.minX, b.maxX - s.midX)
        hh = min(max(hh, minS * max(1 / ratio, 1)), maxH, maxW / ratio)
        let w = hh * ratio
        return CGRect(x: s.midX - w / 2, y: h.top ? ay - hh : ay, width: w, height: hh)
    }

    @ViewBuilder
    private func grid(_ r: CGRect) -> some View {
        let lines = straightening ? 9 : (startRect != nil ? 3 : 0)
        if lines > 0 {
            Path { p in
                for i in 1..<lines {
                    let fx = r.minX + r.width * CGFloat(i) / CGFloat(lines)
                    let fy = r.minY + r.height * CGFloat(i) / CGFloat(lines)
                    p.move(to: CGPoint(x: fx, y: r.minY))
                    p.addLine(to: CGPoint(x: fx, y: r.maxY))
                    p.move(to: CGPoint(x: r.minX, y: fy))
                    p.addLine(to: CGPoint(x: r.maxX, y: fy))
                }
            }
            .stroke(Color.white.opacity(straightening ? 0.35 : 0.6), lineWidth: 0.5)
        }
    }

    private func border(_ r: CGRect) -> some View {
        ZStack {
            Path { p in p.addRect(r) }
                .stroke(Color.white.opacity(0.9), lineWidth: 1)
            // Thick corner brackets, as in Photos.
            Path { p in
                let l: CGFloat = 22
                for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0),
                                       (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
                    p.move(to: CGPoint(x: x + l * CGFloat(dx), y: y))
                    p.addLine(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x, y: y + l * CGFloat(dy)))
                }
            }
            .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .square))
        }
    }
}
