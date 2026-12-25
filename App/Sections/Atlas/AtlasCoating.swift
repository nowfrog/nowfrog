import AVFoundation
import CoreGraphics
import QuartzCore
import UIKit
import os
import NowfrogCore

/// The scratch-card ("gratta e vinci") look of unexplored land: a grey metallic coating, finely brushed, with a soft
/// diagonal sheen. Drawn by the globe texture, the country map and the scratch layers alike.
enum AtlasCoating {
    /// 128 × 128 grey brushed-metal grain (mid grey = no change when drawn with the overlay blend), the same every launch.
    static let grain: AtlasImage? = makeGrain()

    static func base(dark: Bool) -> AtlasPalette.RGB { AtlasPalette.land(dark: dark) }

    /// Fills `clip` (even-odd) with the coating: base grey, brushed grain tiled every `grainSize` units, then a sheen
    /// across `bounds`. `alpha` < 1 lets a tint underneath show through (a visited country's greener land).
    static func paint(_ ctx: CGContext, clip: CGPath, bounds: CGRect, dark: Bool, grainSize: CGFloat,
                      fill: AtlasPalette.RGB? = nil, alpha: CGFloat = 1, sheen: Bool = true) {
        ctx.saveGState()
        ctx.addPath(clip)
        ctx.clip(using: .evenOdd)
        let b = fill ?? base(dark: dark)
        ctx.setFillColor(CGColor(srgbRed: b.r, green: b.g, blue: b.b, alpha: alpha))
        ctx.fill(bounds)
        if let grain, grainSize > 0 {
            ctx.saveGState()
            ctx.setBlendMode(.overlay)
            ctx.setAlpha(dark ? 0.55 : 0.7)
            ctx.draw(grain.cg, in: CGRect(x: bounds.minX, y: bounds.minY, width: grainSize, height: grainSize), byTiling: true)
            ctx.restoreGState()
        }
        if sheen { drawSheen(ctx, bounds: bounds, dark: dark) }
        ctx.restoreGState()
    }

    /// A soft diagonal band of light, like a lamp on foil.
    static func drawSheen(_ ctx: CGContext, bounds: CGRect, dark: Bool) {
        let a: CGFloat = dark ? 0.10 : 0.22
        let colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: a), CGColor(gray: 1, alpha: 0),
                      CGColor(gray: 1, alpha: a * 0.5), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors,
                                 locations: [0, 0.32, 0.5, 0.68, 1]) else { return }
        ctx.saveGState()
        ctx.setBlendMode(.screen)
        ctx.drawLinearGradient(g, start: CGPoint(x: bounds.minX, y: bounds.minY), end: CGPoint(x: bounds.maxX, y: bounds.maxY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func makeGrain() -> AtlasImage? {
        let n = 128
        var rng: UInt64 = 0x5EED_A71A5
        func next() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double(rng >> 11) / Double(1 << 53)
        }
        var raw = [Double](repeating: 0, count: n * n)
        for i in raw.indices { raw[i] = next() }
        // brushed: averaged along x (wrapping, so the tile repeats seamlessly), plus a little fine grain
        var px = [UInt8](repeating: 128, count: n * n)
        let r = 7
        for y in 0..<n {
            for x in 0..<n {
                var s = 0.0
                for k in -r...r { s += raw[y * n + (x + k + n) % n] }
                let streak = s / Double(2 * r + 1) - 0.5
                let fine = raw[((y * 7) % n) * n + (x * 3 + y) % n] - 0.5
                let v = 0.5 + streak * 1.9 + fine * 0.12
                px[y * n + x] = UInt8(max(0, min(255, v * 255)))
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.linearGray) ?? Optional(CGColorSpaceCreateDeviceGray()),
              let provider = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                                decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return AtlasImage(cg: img)
    }
}

// MARK: - Coin, particles, sound, haptics

/// Everything that happens while a coin scratches: the coin itself (following a finger or a stroke), coating flakes
/// and dust, a light scratching sound and haptic ticks; then the flourish when a place is revealed. Shared by the
/// manual Scratch mode and the automatic reveal.
@MainActor
final class AtlasScratchFX {
    let coin = UIImageView()
    private let dust = CAEmitterLayer()
    private weak var host: UIView?
    private let sound = AtlasScratchSound()
    private let impact = UIImpactFeedbackGenerator(style: .light)
    private let success = UINotificationFeedbackGenerator()
    private var travelled: CGFloat = 0
    private var lastPoint: CGPoint?
    private var lastTime: CFTimeInterval = 0
    private var idle: Task<Void, Never>?
    var dark = false {
        didSet { dust.emitterCells = Self.dustCells(dark: dark) }
    }

    static let coinSize: CGFloat = 54

    init() {
        coin.image = Self.coinImage(diameter: Self.coinSize)
        coin.bounds = CGRect(x: 0, y: 0, width: Self.coinSize, height: Self.coinSize)
        coin.isUserInteractionEnabled = false
        coin.alpha = 0
        coin.layer.shadowColor = UIColor.black.cgColor
        coin.layer.shadowOpacity = 0.28
        coin.layer.shadowRadius = 5
        coin.layer.shadowOffset = CGSize(width: 0, height: 3)
        dust.emitterShape = .circle
        dust.emitterMode = .outline
        dust.emitterSize = CGSize(width: 18, height: 18)
        dust.renderMode = .unordered
        dust.birthRate = 0
        dust.emitterCells = Self.dustCells(dark: false)
    }

    func attach(to view: UIView) {
        host = view
        view.layer.addSublayer(dust)
        view.addSubview(coin)
        impact.prepare()
    }

    func detach() {
        idle?.cancel()
        sound.stop()
        coin.removeFromSuperview()
        dust.removeFromSuperlayer()
    }

    /// The coin at `p` (host coordinates); `scratching` when it is pressed on the coating (flakes, sound, ticks).
    func move(to p: CGPoint, scratching: Bool) {
        let now = CACurrentMediaTime()
        let d = lastPoint.map { hypot(p.x - $0.x, p.y - $0.y) } ?? 0
        let dt = max(1.0 / 120, now - lastTime)
        let speed = min(1, d / CGFloat(dt) / 900) // points per second → 0...1
        lastPoint = p
        lastTime = now
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // the coin sits a little above the finger, slightly tilted with the motion, so the scratch stays visible
        coin.center = CGPoint(x: p.x + 10, y: p.y - 26)
        coin.transform = CGAffineTransform(rotationAngle: CGFloat(sin(now * 3) * 0.12) + speed * 0.2)
        dust.emitterPosition = p
        dust.birthRate = scratching ? Float(0.25 + speed * 1.6) : 0
        CATransaction.commit()
        if coin.alpha < 1 { UIView.animate(withDuration: 0.12) { self.coin.alpha = 1 } }
        guard scratching else { sound.set(intensity: 0); return }
        sound.set(intensity: Float(0.25 + speed * 0.75))
        travelled += d
        if travelled > 26 {
            impact.impactOccurred(intensity: 0.3 + speed * 0.6)
            travelled = 0
        }
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            self?.dust.birthRate = 0
            self?.sound.set(intensity: 0)
        }
    }

    /// The coin lifted (finger up, stroke done).
    func lift() {
        lastPoint = nil
        dust.birthRate = 0
        sound.set(intensity: 0)
        UIView.animate(withDuration: 0.2) { self.coin.alpha = 0 }
    }

    /// The rest of the coating clears: a shimmer sweeps the place and light confetti pops (a crossfade only with
    /// Reduce Motion). `shape` is the place's outline in `layer` coordinates.
    func flourish(shape: CGPath, in layer: CALayer, reduceMotion: Bool) {
        success.notificationOccurred(.success)
        guard !reduceMotion else { return }
        let bounds = shape.boundingBoxOfPath
        let shimmer = CAGradientLayer()
        shimmer.frame = bounds.insetBy(dx: -bounds.width * 0.1, dy: -bounds.height * 0.1)
        shimmer.startPoint = CGPoint(x: 0, y: 0.2)
        shimmer.endPoint = CGPoint(x: 1, y: 0.8)
        shimmer.colors = [UIColor.white.withAlphaComponent(0).cgColor, UIColor.white.withAlphaComponent(0.75).cgColor,
                          UIColor.white.withAlphaComponent(0).cgColor]
        shimmer.locations = [-0.6, -0.3, 0]
        let mask = CAShapeLayer()
        var t = CGAffineTransform(translationX: -shimmer.frame.minX, y: -shimmer.frame.minY)
        mask.path = shape.copy(using: &t)
        mask.fillRule = .evenOdd
        shimmer.mask = mask
        layer.addSublayer(shimmer)
        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.6, -0.3, 0]
        sweep.toValue = [1, 1.3, 1.6]
        sweep.duration = 0.7
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sweep.isRemovedOnCompletion = false
        sweep.fillMode = .forwards
        shimmer.add(sweep, forKey: "sweep")

        let confetti = CAEmitterLayer()
        confetti.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        confetti.emitterShape = .rectangle
        confetti.emitterSize = CGSize(width: min(bounds.width, 220), height: min(bounds.height, 160))
        confetti.renderMode = .unordered
        confetti.emitterCells = Self.confettiCells()
        layer.addSublayer(confetti)
        confetti.beginTime = CACurrentMediaTime()
        transient += [shimmer, confetti]
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            self?.stopConfetti()
            try? await Task.sleep(for: .milliseconds(1600))
            self?.clearTransient()
        }
    }

    /// Shimmer and confetti layers of the last flourishes.
    private var transient: [CALayer] = []

    private func stopConfetti() {
        for case let e as CAEmitterLayer in transient { e.birthRate = 0 }
    }

    private func clearTransient() {
        transient.forEach { $0.removeFromSuperlayer() }
        transient = []
    }

    // MARK: drawing

    /// A gold coin seen from above: reeded rim, inner ring, an embossed leaf and a soft highlight.
    static func coinImage(diameter d: CGFloat) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { r in
            let ctx = r.cgContext
            let rect = CGRect(x: 1, y: 1, width: d - 2, height: d - 2)
            let center = CGPoint(x: d / 2, y: d / 2)
            let space = CGColorSpace(name: CGColorSpace.sRGB)
            let gold = [UIColor(red: 1, green: 0.93, blue: 0.66, alpha: 1).cgColor,
                        UIColor(red: 0.86, green: 0.7, blue: 0.32, alpha: 1).cgColor,
                        UIColor(red: 0.62, green: 0.46, blue: 0.16, alpha: 1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: space, colors: gold, locations: [0, 0.65, 1]) {
                ctx.saveGState()
                ctx.addEllipse(in: rect)
                ctx.clip()
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: d * 0.38, y: d * 0.34), startRadius: 0,
                                       endCenter: center, endRadius: d / 2, options: [.drawsAfterEndLocation])
                ctx.restoreGState()
            }
            // reeded edge
            ctx.setStrokeColor(UIColor(red: 0.55, green: 0.4, blue: 0.12, alpha: 0.55).cgColor)
            ctx.setLineWidth(1)
            for i in 0..<60 {
                let a = Double(i) / 60 * 2 * .pi
                ctx.move(to: CGPoint(x: center.x + cos(a) * (d / 2 - 1), y: center.y + sin(a) * (d / 2 - 1)))
                ctx.addLine(to: CGPoint(x: center.x + cos(a) * (d / 2 - 4), y: center.y + sin(a) * (d / 2 - 4)))
            }
            ctx.strokePath()
            ctx.setStrokeColor(UIColor(red: 0.6, green: 0.45, blue: 0.15, alpha: 0.7).cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: rect.insetBy(dx: d * 0.13, dy: d * 0.13))
            // embossed leaf (the Atlas green style), light from the top left
            let leaf = UIImage(systemName: "leaf.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: d * 0.32,
                                                                                                       weight: .bold))
            if let leaf {
                let s = leaf.size
                let o = CGRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height)
                leaf.withTintColor(UIColor(white: 1, alpha: 0.5), renderingMode: .alwaysOriginal).draw(in: o.offsetBy(dx: -0.8, dy: -0.8))
                leaf.withTintColor(UIColor(red: 0.5, green: 0.36, blue: 0.1, alpha: 0.75), renderingMode: .alwaysOriginal).draw(in: o)
            }
            ctx.setFillColor(UIColor(white: 1, alpha: 0.35).cgColor)
            ctx.fillEllipse(in: CGRect(x: d * 0.22, y: d * 0.14, width: d * 0.32, height: d * 0.16))
        }
    }

    private static func flake(_ size: CGSize, color: UIColor) -> CGImage? {
        UIGraphicsImageRenderer(size: size).image { r in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 0, y: size.height * 0.4))
            p.addLine(to: CGPoint(x: size.width * 0.6, y: 0))
            p.addLine(to: CGPoint(x: size.width, y: size.height * 0.55))
            p.addLine(to: CGPoint(x: size.width * 0.35, y: size.height))
            p.close()
            color.setFill()
            p.fill()
            r.cgContext.setFillColor(UIColor(white: 1, alpha: 0.35).cgColor)
            r.cgContext.fill(CGRect(x: size.width * 0.3, y: size.height * 0.3, width: size.width * 0.3, height: 1))
        }.cgImage
    }

    private static func dot(_ d: CGFloat) -> CGImage? {
        UIGraphicsImageRenderer(size: CGSize(width: d, height: d)).image { _ in
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: d, height: d)).fill()
        }.cgImage
    }

    static func dustCells(dark: Bool) -> [CAEmitterCell] {
        let g = AtlasCoating.base(dark: dark)
        let grey = UIColor(red: g.r, green: g.g, blue: g.b, alpha: 1)
        let flakes = CAEmitterCell()
        flakes.contents = flake(CGSize(width: 7, height: 6), color: grey)
        flakes.birthRate = 70
        flakes.lifetime = 0.75
        flakes.lifetimeRange = 0.3
        flakes.velocity = 90
        flakes.velocityRange = 60
        flakes.emissionLongitude = .pi / 2
        flakes.emissionRange = .pi * 0.9
        flakes.yAcceleration = 520
        flakes.spin = 0
        flakes.spinRange = 9
        flakes.scale = 0.75
        flakes.scaleRange = 0.4
        flakes.alphaSpeed = -1
        let dust = CAEmitterCell()
        dust.contents = dot(4)
        dust.color = grey.withAlphaComponent(0.4).cgColor
        dust.birthRate = 45
        dust.lifetime = 1.1
        dust.velocity = 26
        dust.velocityRange = 20
        dust.emissionRange = .pi * 2
        dust.yAcceleration = 50
        dust.scale = 0.5
        dust.scaleRange = 0.35
        dust.scaleSpeed = 0.5
        dust.alphaSpeed = -0.4
        return [flakes, dust]
    }

    static func confettiCells() -> [CAEmitterCell] {
        let colors: [UIColor] = [UIColor(red: 0.66, green: 0.86, blue: 0.63, alpha: 1), UIColor(red: 0.12, green: 0.48, blue: 0.2, alpha: 1),
                                 UIColor(red: 0.95, green: 0.8, blue: 0.4, alpha: 1), .white]
        return colors.map { c in
            let cell = CAEmitterCell()
            cell.contents = UIGraphicsImageRenderer(size: CGSize(width: 6, height: 3)).image { _ in
                c.setFill()
                UIRectFill(CGRect(x: 0, y: 0, width: 6, height: 3))
            }.cgImage
            cell.birthRate = 45
            cell.lifetime = 1.4
            cell.velocity = 210
            cell.velocityRange = 90
            cell.emissionLongitude = -.pi / 2
            cell.emissionRange = .pi * 0.8
            cell.yAcceleration = 320
            cell.spin = 3
            cell.spinRange = 8
            cell.scale = 0.9
            cell.scaleRange = 0.4
            cell.alphaSpeed = -0.55
            return cell
        }
    }
}

/// A light scratching sound: band-passed noise with crackle, as loud as the coin is fast. Played only when the phone
/// honours the silent switch for it (the app's audio session is ambient / solo ambient and no other app asks for
/// silence); it never changes the session (the music player owns it).
final class AtlasScratchSound: @unchecked Sendable {
    private struct State {
        var target: Float = 0
        var level: Float = 0
        var seed: UInt32 = 0x1234_5678
        var low: Float = 0
        var high: Float = 0
        var prev: Float = 0
    }

    private let engine = AVAudioEngine()
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var node: AVAudioSourceNode?
    private var running = false

    func set(intensity: Float) {
        state.withLock { $0.target = max(0, min(1, intensity)) }
        if intensity > 0 { start() }
    }

    private static var allowed: Bool {
        let s = AVAudioSession.sharedInstance()
        return (s.category == .ambient || s.category == .soloAmbient) && !s.secondaryAudioShouldBeSilencedHint
    }

    private func start() {
        guard !running, Self.allowed else { return }
        if node == nil {
            let n = Self.makeNode(state)
            engine.attach(n)
            engine.connect(n, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            engine.mainMixerNode.outputVolume = 0.35
            node = n
        }
        do {
            try engine.start()
            running = true
        } catch {
            running = false
        }
    }

    func stop() {
        guard running else { return }
        engine.stop()
        running = false
    }

    /// The render block runs on the audio thread: made outside any actor.
    private nonisolated static func makeNode(_ state: OSAllocatedUnfairLock<State>) -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            var s = state.withLock { $0 }
            let n = Int(frameCount)
            for buffer in abl {
                guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                var st = s
                for i in 0..<n {
                    st.level += (st.target - st.level) * 0.0015
                    st.seed = st.seed &* 1_664_525 &+ 1_013_904_223
                    let white = Float(Int32(bitPattern: st.seed)) / Float(Int32.max)
                    // band-pass: one-pole high-pass (~900 Hz) then low-pass (~5 kHz): a dry, papery hiss
                    st.high = 0.88 * (st.high + white - st.prev)
                    st.prev = white
                    st.low += (st.high - st.low) * 0.5
                    let crackle: Float = (st.seed & 0x3FF) < UInt32(6 * st.level * st.level) ? white * 2.2 : 0
                    out[i] = (st.low * 0.55 + crackle) * st.level * st.level
                }
                s = st
            }
            let done = s
            state.withLock {
                $0 = State(target: $0.target, level: done.level, seed: done.seed, low: done.low, high: done.high,
                           prev: done.prev)
            }
            return noErr
        }
    }
}
