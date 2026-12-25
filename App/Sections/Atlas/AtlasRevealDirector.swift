import QuartzCore
import SwiftUI
import UIKit
import NowfrogCore

/// The "gratta e vinci" when Atlas opens: the places found since the last look (`AtlasRevealPlan`), one at a time in
/// order of first visit. For each, the globe turns to it and zooms in, a coating card lies exactly over the place's
/// outline on screen, and Andrea scratches it off with a coin; under it the globe already shows the place revealed
/// (the detail level drawn with it green). Past ~60 % the rest clears with a flourish, the place is remembered as
/// seen at once, and the next one comes. "Reveal" clears the current one, "Reveal All" the rest.
@MainActor @Observable
final class AtlasRevealDirector {
    struct Inputs {
        let plan: AtlasRevealPlan
        /// The merged file with everything (the end state).
        let file: AtlasFile
        let style: AtlasStyle
        let dark: Bool
        let outlines: AtlasOutlines
        let reduceMotion: Bool
        /// The texture of the end state (what the globe shows once done).
        let finalTexture: UIImage?
        let screenScale: Double
    }

    /// The step on screen (1-based) and how many there are.
    private(set) var number = 0
    private(set) var total = 0
    private(set) var title = ""
    private(set) var subtitle = ""
    /// A card is up, waiting for the coin.
    private(set) var scratching = false
    private(set) var done = false

    @ObservationIgnored var onFinish: (@MainActor (_ summary: String) -> Void)?

    @ObservationIgnored private let globe: AtlasGlobeController
    @ObservationIgnored private let model: AtlasModel
    @ObservationIgnored private let fx = AtlasScratchFX()
    @ObservationIgnored private var card: AtlasScratchCard?
    @ObservationIgnored private var waiting: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var inputs: Inputs?
    @ObservationIgnored private var pan: UIPanGestureRecognizer?
    @ObservationIgnored private var panTarget: AtlasPanTarget?

    init(globe: AtlasGlobeController, model: AtlasModel) {
        self.globe = globe
        self.model = model
    }

    private func paint(_ f: AtlasFile, _ i: Inputs) -> AtlasPaint {
        AtlasPaint(file: f, year: nil, style: i.style, dark: i.dark)
    }

    /// Shows the globe as it was at the last look (the new places still grey) before anything else is drawn.
    func prepare(_ inputs: Inputs) async {
        self.inputs = inputs
        total = inputs.plan.steps.count
        globe.holdsTexture = true
        globe.interactive = false
        if let before = await model.texture(for: paint(inputs.plan.file(inputs.file, afterSteps: 0), inputs),
                                            persist: false) {
            globe.set(texture: before)
        }
        globe.hideDetail()
    }

    /// Runs the whole queue (after `prepare`); returns when every place is revealed (scratched, cleared, or
    /// "Reveal All").
    func play() async {
        guard let inputs else { return }
        fx.dark = inputs.dark
        fx.attach(to: globe.overlay)
        installPan()
        for (k, step) in inputs.plan.steps.enumerated() {
            if cancelled { break }
            await run(step, index: k, inputs)
        }
        finish()
    }

    /// Clears the place on screen without scratching it.
    func revealCurrent() {
        if let card, !card.revealed { card.reveal() } else { resume() }
    }

    /// Clears every place left at once.
    func revealAll() {
        cancelled = true
        card?.reveal()
        resume()
    }

    private func resume() {
        let w = waiting
        waiting = nil
        w?.resume()
    }

    // MARK: one place

    private func run(_ step: AtlasRevealPlan.Step, index k: Int, _ i: Inputs) async {
        let plan = i.plan
        number = k + 1
        let unitLabel = i.file.country(step.country)?.unitLabel ?? "places"
        let countryName = i.file.country(step.country)?.name ?? step.country
        switch step {
        case let .country(id, units):
            title = i.file.country(id)?.name ?? id
            let n = units.count
            subtitle = n == 0 ? "New country"
                : "New country · \(n.formatted()) \(n == 1 ? AtlasLabels.singular(unitLabel) : unitLabel)"
        case let .unit(id, _):
            title = i.file.units.first { $0.id == id }?.name ?? id
            subtitle = "New \(AtlasLabels.singular(unitLabel)) in \(countryName)"
        }
        // the world as it will be once this place is scratched (drawn while the globe turns)
        let afterPaint = paint(plan.file(i.file, afterSteps: k + 1), i)
        let model = self.model
        let afterTexture = Task { await model.texture(for: afterPaint, persist: false) }

        let target = step.isCountry ? i.outlines.world.first { $0.id == step.id }
            : (i.outlines.units.first { $0.id == step.id } ?? model.outline(step.id))
        var hadCard = false
        if let target {
            let box = step.isCountry ? target.mainBox : target.box
            let cam = globe.framing(box, fill: step.isCountry ? 0.62 : 0.4, minDistance: AtlasGlobeCamera.revealMinDistance)
            await globe.flyAndWait(to: cam, duration: i.reduceMotion ? 0 : 1.25)
            guard !cancelled else { return }
            let rings = screenRings(target, mainBox: step.isCountry ? box : nil)
            if !rings.isEmpty,
               let c = AtlasScratchCard(rings: rings, host: globe.overlay, fx: fx, dark: i.dark, reduceMotion: i.reduceMotion) {
                card = c
                hadCard = true
                globe.overlay.takesTouches = true
                scratching = true
                // under the card, the place already revealed: the next texture differs from this one only there
                if let t = await afterTexture.value, !cancelled { globe.set(texture: t) }
                // and sharp when close enough
                if let detail = await model.detail(for: globe.camera, paint: afterPaint, screenScale: i.screenScale),
                   !cancelled {
                    globe.set(detail: detail.image, box: detail.box)
                }
                if !c.revealed && !cancelled {
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        waiting = cont
                        c.onRevealed = { [weak self] in self?.resume() }
                    }
                }
                scratching = false
                globe.overlay.takesTouches = false
            }
        }
        // remembered at once: quitting now reveals only the rest next time
        model.saveRevealed(plan.seen(afterSteps: k + 1, base: model.seen))
        if !hadCard, let t = await afterTexture.value { globe.set(texture: t, crossfade: true) }
        guard !cancelled else { return }
        try? await Task.sleep(for: .milliseconds(i.reduceMotion ? 300 : 900))
        card?.remove()
        card = nil
    }

    /// The place's outline on screen (the overlay's points): the rings facing the viewer, a country's next to its
    /// mainland only (a territory on the other side of the world is revealed with the rest).
    private func screenRings(_ o: AtlasOutline, mainBox: AtlasBox?) -> [[CGPoint]] {
        let rings = mainBox.map { o.rings(near: $0, degrees: 4) } ?? o.rings
        var out: [[CGPoint]] = []
        for ring in rings where ring.count >= 3 {
            let step = max(1, ring.count / 900)
            var pts: [CGPoint] = []
            var visible = true
            for idx in stride(from: 0, to: ring.count, by: step) {
                let s = globe.screen(ring[idx])
                guard s.visible else { visible = false; break }
                pts.append(CGPoint(x: s.x, y: s.y))
            }
            if visible, pts.count >= 3 { out.append(pts) }
        }
        return out
    }

    private func finish() {
        guard !done, let i = inputs else { return }
        done = true
        resume()
        card?.remove()
        card = nil
        fx.lift()
        fx.detach()
        removePan()
        globe.overlay.takesTouches = false
        model.markRevealed()
        if let t = i.finalTexture { globe.set(texture: t, crossfade: true) }
        globe.holdsTexture = false
        globe.interactive = true
        globe.hideDetail()
        if !i.reduceMotion {
            var c = globe.camera
            c.distance = max(c.distance, AtlasGlobeCamera.homeDistance)
            globe.fly(to: c, duration: 1.0)
        }
        onFinish?(i.plan.summary)
    }

    // MARK: the coin

    private func installPan() {
        let target = AtlasPanTarget { [weak self] g in self?.panned(g) }
        let g = UIPanGestureRecognizer(target: target, action: #selector(AtlasPanTarget.fire(_:)))
        g.maximumNumberOfTouches = 1
        globe.overlay.addGestureRecognizer(g)
        pan = g
        panTarget = target
    }

    private func removePan() {
        if let pan { globe.overlay.removeGestureRecognizer(pan) }
        pan = nil
        panTarget = nil
    }

    private func panned(_ g: UIPanGestureRecognizer) {
        guard let card else { return }
        let p = g.location(in: globe.overlay)
        switch g.state {
        case .began:
            let t = g.translation(in: globe.overlay)
            card.begin(at: CGPoint(x: p.x - t.x, y: p.y - t.y))
            card.scratch(to: p)
        case .changed:
            card.scratch(to: p)
        default:
            card.end()
        }
    }
}

/// An Objective-C target for a gesture, calling a closure.
@MainActor
final class AtlasPanTarget: NSObject {
    private let action: (UIPanGestureRecognizer) -> Void

    init(_ action: @escaping (UIPanGestureRecognizer) -> Void) {
        self.action = action
    }

    @objc func fire(_ g: UIPanGestureRecognizer) { action(g) }
}
