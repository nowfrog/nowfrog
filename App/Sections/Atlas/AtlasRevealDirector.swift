import QuartzCore
import SceneKit
import SwiftUI
import UIKit
import NowfrogCore

/// The automatic "gratta e vinci" when Atlas opens: for each place visited since the last look (`AtlasRevealPlan`), the
/// camera flies there and a coin scratches the grey coating off in a natural zig-zag, revealing the green (or the
/// flag). Tap to skip; then "+3 comuni, +1 country". Reduce Motion: a crossfade.
///
/// On the globe the coating of the place is a separate textured layer over the sphere (`addPatch`), erased along the
/// stroke in its own bitmap every frame; under it a sharper patch shows the place already revealed.
@MainActor
final class AtlasRevealDirector {
    struct Inputs {
        let plan: AtlasRevealPlan
        let before: AtlasPaint
        let after: AtlasPaint
        let outlines: AtlasOutlines
        let flags: [String: AtlasImage]
        let beforeTexture: UIImage
        let afterTexture: UIImage
        let reduceMotion: Bool
    }

    /// One place being scratched (state of the frame callback).
    private final class Scratch {
        let coating: CGContext
        let node: SCNNode
        let path: [AtlasProjection.Pixel]
        let brush: Double
        let duration: Double
        let toPoint: (AtlasProjection.Pixel) -> AtlasPoint
        var lastIndex = 0
        var last: CGPoint
        var rng = SystemRandomNumberGenerator()

        init(coating: CGContext, node: SCNNode, path: [AtlasProjection.Pixel], brush: Double, duration: Double,
             toPoint: @escaping (AtlasProjection.Pixel) -> AtlasPoint) {
            self.coating = coating
            self.node = node
            self.path = path
            self.brush = brush
            self.duration = duration
            self.toPoint = toPoint
            last = path.first.map { CGPoint(x: $0.x, y: $0.y) } ?? .zero
        }
    }

    private let handle: AtlasGlobeHandle
    private let overlayHolder: AtlasOverlayHolder
    private var overlay: UIView? { overlayHolder.view }
    private let fx = AtlasScratchFX()
    private var patches: [SCNNode] = []
    private var dying: [SCNNode] = []
    private var cancelled = false
    private var finished = false
    private var link: AtlasFrameLink?
    private var scratch: Scratch?
    private var inputs: Inputs?
    var onFinish: (@MainActor (_ summary: String) -> Void)?

    init(handle: AtlasGlobeHandle, overlay: AtlasOverlayHolder) {
        self.handle = handle
        overlayHolder = overlay
    }

    func play(_ inputs: Inputs) async {
        guard let ctl = handle.controller else { return }
        self.inputs = inputs
        handle.holdsTexture = true
        ctl.set(texture: inputs.beforeTexture)
        fx.dark = inputs.after.dark
        if let overlay { fx.attach(to: overlay) }
        if !inputs.reduceMotion {
            try? await Task.sleep(for: .milliseconds(500))
            for step in inputs.plan.steps {
                if cancelled { break }
                await run(step, inputs, ctl)
            }
        }
        finish()
    }

    /// Tap: everything is revealed at once.
    func skip() {
        cancelled = true
        link?.stop()
        finish()
    }

    private func finish() {
        guard !finished, let inputs else { return }
        finished = true
        let ctl = handle.controller
        fx.lift()
        ctl?.set(texture: inputs.afterTexture, crossfade: true)
        dying = patches
        patches = []
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            self?.cleanUp()
        }
        handle.holdsTexture = false
        if !inputs.reduceMotion, let last = inputs.plan.steps.last, let o = outline(last, inputs) {
            ctl?.fly(to: AtlasPoint(lon: (o.box.west + o.box.east) / 2, lat: (o.box.south + o.box.north) / 2),
                     distance: 3.2, duration: 1.1)
        }
        onFinish?(inputs.plan.summary)
    }

    private func cleanUp() {
        dying.forEach { $0.removeFromParentNode() }
        dying = []
        fx.detach()
    }

    // MARK: one place

    private func outline(_ step: AtlasRevealPlan.Step, _ inputs: Inputs) -> AtlasOutline? {
        switch step {
        case let .country(id, _): return inputs.outlines.world.first { $0.id == id }
        case let .unit(id, _): return inputs.outlines.units.first { $0.id == id }
        }
    }

    private func run(_ step: AtlasRevealPlan.Step, _ inputs: Inputs, _ ctl: AtlasGlobeController) async {
        guard let target = outline(step, inputs) else { return }
        let isCountry: Bool
        if case .country = step { isCountry = true } else { isCountry = false }
        // a country's patch covers its largest landmass (Alaska or an island far away reveal with the final crossfade)
        guard var box = isCountry ? Self.mainBox(target) : target.box, box.width < 180 else { return }
        if isCountry {
            box = Self.padded(box, by: 0.08, min: 0.5)
        } else {
            box = Self.padded(box, by: 0.8, min: 0.12) // the neighbourhood, sharp, around the comune
        }
        let viewSize = ctl.hostView?.bounds.size ?? CGSize(width: 390, height: 700)
        let aspect = Double(viewSize.height / max(viewSize.width, 1))
        let degrees = max(box.height, box.width * aspect) * (isCountry ? 1.35 : 1.2)
        let center = AtlasPoint(lon: (box.west + box.east) / 2, lat: (box.south + box.north) / 2)
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            ctl.fly(to: center, distance: AtlasGlobeController.distance(showing: degrees), duration: 1.0) { c.resume() }
        }
        guard !cancelled else { return }

        // the place under its coating: a sharp patch (before around, after inside) and the coating above it
        let longest = 1024.0
        let k = longest / max(box.width, box.height)
        let pw = max(64, Int(box.width * k)), ph = max(64, Int(box.height * k)), margin = 2
        let before = inputs.before, after = inputs.after, outlines = inputs.outlines, flags = inputs.flags
        let revealed = await Task.detached(priority: .userInitiated) {
            AtlasTextureRenderer.renderPatch(paint: before, outlines: outlines, flags: flags, box: box, width: pw,
                                             height: ph, margin: margin, reveal: (after, target))
        }.value
        guard !cancelled, let revealed else { return }
        let toPixel = { (p: AtlasPoint) -> CGPoint in
            CGPoint(x: Double(margin) + (p.lon - box.west) / box.width * Double(pw),
                    y: Double(margin) + (box.north - p.lat) / box.height * Double(ph))
        }
        let shape = CGMutablePath()
        for ring in target.rings where ring.count >= 3 {
            shape.addLines(between: ring.map(toPixel))
            shape.closeSubpath()
        }
        guard let coating = Self.coatingContext(width: pw + 2 * margin, height: ph + 2 * margin, shape: shape,
                                                dark: after.dark),
              let firstCoat = coating.makeImage() else { return }
        patches.append(ctl.addPatch(revealed.cg, box: box, margin: margin, lift: 0.0015))
        let coatNode = ctl.addPatch(firstCoat, box: box, margin: margin, lift: 0.003)
        patches.append(coatNode)

        // the coin's zig-zag over the place, in patch pixels
        let sb = shape.boundingBoxOfPath
        let brush = max(sb.width, sb.height) / (isCountry ? 6.5 : 4.5) + 6
        let path = AtlasStrokes.zigzag(minX: sb.minX, minY: sb.minY, maxX: sb.maxX, maxY: sb.maxY, brush: brush,
                                       seed: AtlasStrokes.seed(target.id))
        let toPoint = { (p: AtlasProjection.Pixel) -> AtlasPoint in
            AtlasPoint(lon: box.west + (p.x - Double(margin)) / Double(pw) * box.width,
                       lat: box.north - (p.y - Double(margin)) / Double(ph) * box.height)
        }
        coating.setBlendMode(.clear)
        coating.setLineCap(.round)
        coating.setLineJoin(.round)
        coating.setLineWidth(brush)
        scratch = Scratch(coating: coating, node: coatNode, path: path, brush: brush, duration: isCountry ? 2.6 : 1.7,
                          toPoint: toPoint)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let l = AtlasFrameLink { [weak self] t in
                self?.frame(t) ?? true
            } onStop: {
                done.resume()
            }
            link = l
            l.start()
        }
        scratch = nil
        link = nil
        fx.lift()
        guard !cancelled else { return }
        // the rest of the coating clears with a flourish
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.35
        coatNode.opacity = 0
        SCNTransaction.commit()
        if let overlay, let screenShape = screenPath(target, ctl, overlay) {
            fx.flourish(shape: screenShape, in: overlay.layer, reduceMotion: inputs.reduceMotion)
        }
        try? await Task.sleep(for: .milliseconds(650))
    }

    /// One frame of the coin: erase through every corner passed since the last frame, with a ragged edge like a real
    /// coin, move the coin and the flakes. True when the stroke is done.
    private func frame(_ t: Double) -> Bool {
        guard let sc = scratch, !cancelled, let ctl = handle.controller else { return true }
        let f = min(1, t / sc.duration)
        let eased = f < 0.5 ? 2 * f * f : 1 - pow(-2 * f + 2, 2) / 2
        guard let at = AtlasStrokes.point(along: sc.path, fraction: eased) else { return true }
        let c = sc.coating
        c.beginPath()
        c.move(to: sc.last)
        if at.segment > sc.lastIndex {
            for i in (sc.lastIndex + 1)...at.segment where i < sc.path.count {
                c.addLine(to: CGPoint(x: sc.path[i].x, y: sc.path[i].y))
            }
        }
        let now = CGPoint(x: at.point.x, y: at.point.y)
        c.addLine(to: now)
        c.strokePath()
        for _ in 0..<3 {
            let a = Double.random(in: 0..<(2 * .pi), using: &sc.rng)
            let r = sc.brush * Double.random(in: 0.35...0.6, using: &sc.rng)
            let d = sc.brush * Double.random(in: 0.1...0.25, using: &sc.rng)
            c.fillEllipse(in: CGRect(x: now.x + cos(a) * r - d / 2, y: now.y + sin(a) * r - d / 2, width: d, height: d))
        }
        sc.last = now
        sc.lastIndex = at.segment
        if let img = c.makeImage() { sc.node.geometry?.firstMaterial?.diffuse.contents = img }
        if let host = ctl.hostView, let overlay, let sp = ctl.screenPoint(sc.toPoint(at.point)) {
            fx.move(to: host.convert(sp, to: overlay), scratching: true)
        }
        return f >= 1
    }

    /// The outline on screen (overlay coordinates), for the shimmer; nil when not all of it faces the viewer.
    private func screenPath(_ o: AtlasOutline, _ ctl: AtlasGlobeController, _ overlay: UIView) -> CGPath? {
        guard let host = ctl.hostView else { return nil }
        let path = CGMutablePath()
        for ring in o.rings where ring.count >= 3 {
            let step = max(1, ring.count / 240)
            var pts: [CGPoint] = []
            for i in stride(from: 0, to: ring.count, by: step) {
                guard let sp = ctl.screenPoint(ring[i]) else { return nil }
                pts.append(host.convert(sp, to: overlay))
            }
            path.addLines(between: pts)
            path.closeSubpath()
        }
        return path.isEmpty ? nil : path
    }

    // MARK: geometry

    /// Box of the largest ring (by box area).
    static func mainBox(_ o: AtlasOutline) -> AtlasBox? {
        var best: AtlasBox?
        var bestArea = -1.0
        for ring in o.rings where ring.count >= 3 {
            let lons = ring.map(\.lon), lats = ring.map(\.lat)
            guard let w = lons.min(), let e = lons.max(), let s = lats.min(), let n = lats.max() else { continue }
            let area = (e - w) * (n - s)
            if area > bestArea {
                bestArea = area
                best = AtlasBox(west: w, south: s, east: e, north: n)
            }
        }
        return best
    }

    static func padded(_ b: AtlasBox, by f: Double, min m: Double) -> AtlasBox {
        let w = max(b.width * (1 + 2 * f), m), h = max(b.height * (1 + 2 * f), m)
        let cx = (b.west + b.east) / 2, cy = (b.south + b.north) / 2
        return AtlasBox(west: cx - w / 2, south: max(-89, cy - h / 2), east: cx + w / 2, north: min(89, cy + h / 2))
    }

    /// The coating of one place: transparent outside its outline (patch pixels, y down).
    static func coatingContext(width: Int, height: Int, shape: CGPath, dark: Bool) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        AtlasCoating.paint(ctx, clip: shape, bounds: CGRect(x: 0, y: 0, width: width, height: height), dark: dark,
                           grainSize: CGFloat(max(width, height)) / 5)
        // the edge of the coating, slightly raised
        ctx.addPath(shape)
        ctx.setStrokeColor(CGColor(gray: dark ? 0.75 : 0.95, alpha: 0.5))
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        return ctx
    }
}

/// A display link calling `tick` with the seconds since start until it returns true (or `stop()`), then `onStop`.
@MainActor
final class AtlasFrameLink: NSObject {
    private var link: CADisplayLink?
    private var start0: CFTimeInterval = 0
    private let tick: @MainActor (Double) -> Bool
    private let onStop: @MainActor () -> Void

    init(tick: @escaping @MainActor (Double) -> Bool, onStop: @escaping @MainActor () -> Void) {
        self.tick = tick
        self.onStop = onStop
    }

    func start() {
        start0 = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(frame))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func frame() {
        if tick(CACurrentMediaTime() - start0) { stop() }
    }

    func stop() {
        guard let l = link else { return }
        l.invalidate()
        link = nil
        onStop()
    }
}

/// The overlay view, once SwiftUI made it.
@MainActor
final class AtlasOverlayHolder {
    weak var view: UIView?
}

/// A transparent view over the globe for the coin, flakes and the flourish (taps go to SwiftUI for skipping).
struct AtlasRevealOverlay: UIViewRepresentable {
    let holder: AtlasOverlayHolder

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        holder.view = v
        return v
    }

    func updateUIView(_ view: UIView, context: Context) {
        holder.view = view
    }
}
